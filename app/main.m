// OMP Switchboard — menu-bar app for macOS (Objective-C / AppKit)
// Lists live Ghostty terminals joined with omp session registry entries and
// focuses the chosen terminal via Ghostty's AppleScript interface.
// Global hotkey ⌘⇧O opens a Spotlight-style switcher panel.
// Build: ./build.sh

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <libproc.h>

static NSString *const kBundleID = @"com.mitchellh.ghostty";
static const CGFloat kPanelWidth = 640;
static const CGFloat kSearchHeight = 46;
static const CGFloat kRowHeight = 46;
static const CGFloat kMaxVisibleRows = 7;

static NSString *HomeDir(void) { return NSHomeDirectory(); }
static NSString *RegistryDir(void) { return [HomeDir() stringByAppendingPathComponent:@".omp/switchboard/registry"]; }
static NSString *TerminalSessionsDir(void) { return [HomeDir() stringByAppendingPathComponent:@".omp/agent/terminal-sessions"]; }

static NSString *RunAppleScript(NSString *source, NSDictionary **errOut) {
	NSAppleScript *script = [[NSAppleScript alloc] initWithSource:source];
	NSDictionary *err = nil;
	NSAppleEventDescriptor *result = [script executeAndReturnError:&err];
	if (errOut) *errOut = err;
	return result.stringValue;
}

static BOOL GhosttyRunning(void) {
	for (NSRunningApplication *app in [[NSWorkspace sharedWorkspace] runningApplications]) {
		if ([app.bundleIdentifier isEqualToString:kBundleID]) return YES;
	}
	return NO;
}

static NSString *const kGhosttyListScript =
	@"tell application \"Ghostty\"\n"
	 @"set out to \"\"\n"
	 @"set d1 to \"@@ROW@@\"\n"
	 @"set d2 to \"@@FLD@@\"\n"
	 @"repeat with w in windows\n"
	 @"repeat with t in tabs of w\n"
	 @"repeat with term in terminals of t\n"
	 @"set out to out & (id of term) & d2 & (tty of term) & d2 & (pid of term as text) & d2 & (name of term) & d2 & (working directory of term) & d1\n"
	 @"end repeat\n"
	 @"end repeat\n"
	 @"end repeat\n"
	 @"end tell\n"
	 @"return out\n";

static NSArray<NSDictionary *> *ListGhosttyTerminals(void) {
	if (!GhosttyRunning()) return @[];
	NSDictionary *err = nil;
	NSString *out = RunAppleScript(kGhosttyListScript, &err);
	if (out.length == 0) return @[];
	NSMutableArray *result = [NSMutableArray array];
	NSString *recSep = @"@@ROW@@";
	NSString *fieldSep = @"@@FLD@@";
	for (NSString *line in [out componentsSeparatedByString:recSep]) {
		if (line.length == 0) continue;
		NSArray *parts = [line componentsSeparatedByString:fieldSep];
		if (parts.count < 5) continue;
		[result addObject:@{
			@"id": parts[0],
			@"tty": parts[1],
			@"pid": @([parts[2] integerValue]),
			@"name": parts[3],
			@"cwd": parts[4],
		}];
	}
	return result;
}

static NSArray<NSDictionary *> *LoadRegistry(void) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSArray *files = [fm contentsOfDirectoryAtPath:RegistryDir() error:nil];
	if (!files) return @[];
	NSMutableArray *entries = [NSMutableArray array];
	for (NSString *f in files) {
		if (![f.pathExtension isEqualToString:@"json"]) continue;
		NSData *data = [NSData dataWithContentsOfFile:[RegistryDir() stringByAppendingPathComponent:f]];
		if (!data) continue;
		id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
		if ([obj isKindOfClass:[NSDictionary class]]) [entries addObject:obj];
	}
	return entries;
}

static NSString *ReadSessionTitle(NSString *path) {
	if (path.length == 0) return nil;
	NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
	if (!fh) return nil;
	NSData *data = [fh readDataOfLength:4096];
	[fh closeFile];
	if (data.length == 0) return nil;
	NSData *nl = [data rangeOfData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, data.length)].location == NSNotFound
		? nil
		: [data subdataWithRange:NSMakeRange(0, [data rangeOfData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, data.length)].location)];
	NSData *line = nl ?: data;
	id obj = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
	if (![obj isKindOfClass:[NSDictionary class]]) return nil;
	id title = obj[@"title"];
	return [title isKindOfClass:[NSString class]] ? title : nil;
}

static NSDictionary *ReadTerminalSession(NSString *ttyBase) {
	NSString *content = [NSString stringWithContentsOfFile:[TerminalSessionsDir() stringByAppendingPathComponent:ttyBase]
	                                              encoding:NSUTF8StringEncoding error:nil];
	if (content.length == 0) return nil;
	NSArray *lines = [content componentsSeparatedByString:@"\n"];
	if (lines.count < 2) return nil;
	return @{ @"cwd": lines[0], @"sessionFile": lines[1] };
}

static NSString *ProcessPath(int pid) {
	char buf[4096];
	int len = proc_pidpath(pid, buf, sizeof(buf));
	if (len <= 0) return nil;
	return [NSString stringWithUTF8String:buf];
}

static NSString *CleanTitle(NSString *raw) {
	if (raw == nil) return @"";
	NSMutableString *s = [NSMutableString string];
	for (NSUInteger i = 0; i < raw.length; ) {
		unichar c = [raw characterAtIndex:i];
		if (CFStringIsSurrogateHighCharacter(c) && i + 1 < raw.length) {
			unichar lo = [raw characterAtIndex:i + 1];
			uint32_t cp = CFStringGetLongCharacterForSurrogatePair(c, lo);
			i += 2;
			if (cp >= 0xF0000 && cp <= 0xFFFFD) continue; // supplementary private use A (nerd font)
			if (cp >= 0xE0000 && cp <= 0xE0FFF) continue; // supplementary private use
			if (cp >= 0x100000 && cp <= 0x10FFFD) continue;
			NSString *pair = [NSString stringWithCharacters:(unichar[]){c, lo} length:2];
			[s appendString:pair];
			continue;
		}
		i += 1;
		if (c >= 0x2800 && c <= 0x28FF) continue;      // braille spinner
		if (c >= 0xE000 && c <= 0xF8FF) continue;      // private use (nerd font)
		if (c == 0xFE0F || c == 0x200D || c == 0x200B) continue;
		[s appendFormat:@"%C", c];
	}
	for (NSString *prefix in @[@"π > ", @"π ", @"π>"]) {
		if ([s hasPrefix:prefix]) {
			[s deleteCharactersInRange:NSMakeRange(0, prefix.length)];
			break;
		}
	}
	return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

@interface SwitchRow : NSObject
@property (nonatomic, copy) NSString *terminalId;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *cwd;
@property (nonatomic, assign) BOOL isOmp;
@end
@implementation SwitchRow
@end

static NSArray<SwitchRow *> *BuildRows(void) {
	NSArray<NSDictionary *> *terminals = ListGhosttyTerminals();
	NSArray<NSDictionary *> *registry = LoadRegistry();
	NSMutableArray<SwitchRow *> *rows = [NSMutableArray array];
	for (NSDictionary *term in terminals) {
		NSString *tty = term[@"tty"];
		NSString *ttyBase = [tty lastPathComponent];
		NSDictionary *reg = nil;
		// 1) live entry whose pid is the terminal's foreground process (exact).
		for (NSDictionary *e in registry) {
			if (e[@"endedAt"] != nil && e[@"endedAt"] != [NSNull null]) continue;
			if ([e[@"pid"] isKindOfClass:[NSNumber class]] && [e[@"pid"] longLongValue] == [term[@"pid"] longLongValue]) { reg = e; break; }
		}
		// 2) live entry on the same tty (foreground process may be a child).
		if (!reg) {
			for (NSDictionary *e in registry) {
				if (e[@"endedAt"] != nil && e[@"endedAt"] != [NSNull null]) continue;
				if ([e[@"tty"] isKindOfClass:[NSString class]] && [e[@"tty"] isEqualToString:ttyBase]) { reg = e; break; }
			}
		}
		// 3) ended entry on the same tty, only as a title memory.
		if (!reg) {
			for (NSDictionary *e in registry) {
				if ([e[@"tty"] isKindOfClass:[NSString class]] && [e[@"tty"] isEqualToString:ttyBase]) { reg = e; break; }
			}
		}
		NSDictionary *termSession = ReadTerminalSession(ttyBase);
		NSString *procPath = ProcessPath([term[@"pid"] intValue]);
		BOOL isOmp = reg != nil || termSession != nil || (procPath && [procPath hasSuffix:@"/omp"]);

		NSString *title = nil;
		if ([reg[@"title"] isKindOfClass:[NSString class]] && [reg[@"title"] length] > 0) title = reg[@"title"];
		if (!title) {
			NSString *sessionFile = [reg[@"sessionFile"] isKindOfClass:[NSString class]] ? reg[@"sessionFile"] : termSession[@"sessionFile"];
			title = ReadSessionTitle(sessionFile);
		}
		if (title.length == 0) title = CleanTitle(term[@"name"]);
		if (title.length == 0) title = [term[@"cwd"] lastPathComponent];
		NSString *cwd = [reg[@"cwd"] isKindOfClass:[NSString class]] ? reg[@"cwd"] : (termSession[@"cwd"] ?: term[@"cwd"]);

		SwitchRow *row = [[SwitchRow alloc] init];
		row.terminalId = term[@"id"] ?: @"";
		row.title = CleanTitle(title ?: @"") ?: @"";
		row.cwd = cwd ?: @"";
		row.isOmp = isOmp;
		[rows addObject:row];
	}
	return rows;
}

static void FocusTerminal(NSString *terminalId) {
	NSString *escaped = [terminalId stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
	// activate 让 Ghostty 成为 active app 并拿到键盘焦点；只 focus terminal 只会把窗口前置，
	// 当切换面板以快捷键激活过本 App 时，输入焦点仍留在面板（accessory app）上。
	NSString *source = [NSString stringWithFormat:
		@"tell application \"Ghostty\"\n"
		 @"activate\n"
		 @"focus terminal id \"%@\"\n"
		 @"end tell", escaped];
	NSDictionary *err = nil;
	RunAppleScript(source, &err);
	if (err) NSLog(@"focus failed: %@", err);
}

static NSString *AbbreviateHome(NSString *path) {
	NSString *home = HomeDir();
	if ([path isEqualToString:home]) return @"~";
	if ([path hasPrefix:[home stringByAppendingString:@"/"]]) {
		return [@"~" stringByAppendingString:[path substringFromIndex:home.length]];
	}
	return path ?: @"";
}

// MARK: - Switcher panel (⌘⇧O)

@class SwitcherController;

@interface SwitcherPanel : NSPanel
@end
@implementation SwitcherPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface SwitcherController : NSObject <NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate>
@property (nonatomic, strong) SwitcherPanel *panel;
@property (nonatomic, strong) NSVisualEffectView *effectView;
@property (nonatomic, strong) NSTextField *searchField;
@property (nonatomic, strong) NSImageView *searchIcon;
@property (nonatomic, strong) NSBox *separator;
@property (nonatomic, strong) NSScrollView *scrollView;
@property (nonatomic, strong) NSTableView *tableView;
@property (nonatomic, strong) NSTableColumn *column;
@property (nonatomic, strong) NSTextField *emptyLabel;
@property (nonatomic, strong) NSArray<SwitchRow *> *allRows;
@property (nonatomic, strong) NSArray<SwitchRow *> *filteredRows;
@property (nonatomic, strong) NSRunningApplication *previousApp;
@end

@implementation SwitcherController

- (instancetype)init {
	self = [super init];
	if (!self) return nil;
	_allRows = @[];
	_filteredRows = @[];
	[self buildPanel];
	return self;
}

- (void)buildPanel {
	self.panel = [[SwitcherPanel alloc] initWithContentRect:NSMakeRect(0, 0, kPanelWidth, kSearchHeight + 1 + 84)
	                                              styleMask:NSWindowStyleMaskBorderless
	                                                backing:NSBackingStoreBuffered
	                                                  defer:NO];
	self.panel.opaque = NO;
	self.panel.backgroundColor = [NSColor clearColor];
	self.panel.hasShadow = YES;
	self.panel.level = NSPopUpMenuWindowLevel;
	self.panel.hidesOnDeactivate = YES;
	self.panel.movableByWindowBackground = NO;
	self.panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
	self.panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

	NSVisualEffectView *effect = [[NSVisualEffectView alloc] initWithFrame:self.panel.contentView.bounds];
	effect.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
	effect.material = NSVisualEffectMaterialHUDWindow;
	effect.blendingMode = NSVisualEffectBlendingModeBehindWindow;
	effect.state = NSVisualEffectStateActive;
	effect.wantsLayer = YES;
	effect.layer.cornerRadius = 12;
	effect.layer.masksToBounds = YES;
	self.effectView = effect;
	self.panel.contentView = effect;

	NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(16, 0, 18, 18)];
	icon.image = [NSImage imageWithSystemSymbolName:@"magnifyingglass" accessibilityDescription:@"search"];
	icon.contentTintColor = [NSColor secondaryLabelColor];
	self.searchIcon = icon;
	[effect addSubview:icon];

	NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(44, 0, kPanelWidth - 58, kSearchHeight - 12)];
	field.font = [NSFont systemFontOfSize:20 weight:NSFontWeightRegular];
	field.bordered = NO;
	field.drawsBackground = NO;
	field.focusRingType = NSFocusRingTypeNone;
	field.placeholderString = @"搜索窗口标题或路径…";
	field.delegate = self;
	field.textColor = [NSColor labelColor];
	field.cell.usesSingleLineMode = YES;
	field.cell.lineBreakMode = NSLineBreakByTruncatingTail;
	self.searchField = field;
	[effect addSubview:field];

	NSBox *sep = [[NSBox alloc] initWithFrame:NSMakeRect(0, 0, kPanelWidth, 1)];
	sep.boxType = NSBoxSeparator;
	sep.transparent = NO;
	self.separator = sep;
	[effect addSubview:sep];

	NSTableView *table = [[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, kPanelWidth, 84)];
	NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"main"];
	col.resizingMask = NSTableColumnAutoresizingMask;
	col.width = kPanelWidth;
	col.minWidth = kPanelWidth;
	col.maxWidth = kPanelWidth;
	[table addTableColumn:col];
	self.column = col;
	table.headerView = nil;
	table.backgroundColor = [NSColor clearColor];
	table.intercellSpacing = NSMakeSize(0, 0);
	table.rowHeight = kRowHeight;
	table.selectionHighlightStyle = NSTableViewSelectionHighlightStyleRegular;
	table.allowsMultipleSelection = NO;
	table.allowsEmptySelection = YES;
	table.refusesFirstResponder = YES;
	table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
	table.autoresizingMask = NSViewWidthSizable;
	if (@available(macOS 11.0, *)) table.style = NSTableViewStyleFullWidth;
	table.dataSource = self;
	table.delegate = self;
	table.target = self;
	table.action = @selector(tableClicked:);
	self.tableView = table;

	NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, kPanelWidth, 84)];
	scroll.drawsBackground = NO;
	scroll.hasVerticalScroller = YES;
	scroll.autohidesScrollers = YES;
	scroll.documentView = table;
	scroll.borderType = NSNoBorder;
	self.scrollView = scroll;
	[effect addSubview:scroll];

	NSTextField *empty = [NSTextField labelWithString:@"没有匹配的窗口"];
	empty.font = [NSFont systemFontOfSize:13 weight:NSFontWeightRegular];
	empty.textColor = [NSColor secondaryLabelColor];
	empty.alignment = NSTextAlignmentCenter;
	empty.hidden = YES;
	self.emptyLabel = empty;
	[effect addSubview:empty];
}

- (void)show {
	self.previousApp = [[NSWorkspace sharedWorkspace] frontmostApplication];
	self.searchField.stringValue = @"";
	self.allRows = @[];
	self.filteredRows = @[];
	[self.tableView reloadData];

	NSScreen *screen = [NSScreen mainScreen];
	NSPoint mouse = [NSEvent mouseLocation];
	for (NSScreen *s in [NSScreen screens]) {
		if (NSPointInRect(mouse, s.frame)) { screen = s; break; }
	}
	if (!screen) screen = [NSScreen mainScreen];

	[self layoutForRowCount:0];
	NSRect f = self.panel.frame;
	CGFloat topY = screen.frame.origin.y + screen.frame.size.height * 0.80;
	f.origin.y = topY - f.size.height;
	f.origin.x = round(screen.frame.origin.x + (screen.frame.size.width - f.size.width) / 2.0);
	[self.panel setFrame:f display:YES];

	[NSApp activateIgnoringOtherApps:YES];
	[self.panel makeKeyAndOrderFront:nil];
	[self.panel makeFirstResponder:self.searchField];

	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSArray<SwitchRow *> *rows = BuildRows();
		dispatch_async(dispatch_get_main_queue(), ^{
			if (!self.panel.isVisible) return;
			self.allRows = rows;
			[self applyFilter];
		});
	});
}

- (void)hide {
	[self.panel orderOut:nil];
	self.allRows = @[];
	self.filteredRows = @[];
}

- (void)hideAndRestoreFocus {
	[self hide];
	NSRunningApplication *prev = self.previousApp;
	if (prev && !prev.terminated) {
		[prev activateWithOptions:0];
	}
}

- (void)layoutForRowCount:(NSInteger)count {
	BOOL empty = (count == 0);
	CGFloat tableH = empty ? 84 : MIN((CGFloat)count, kMaxVisibleRows) * kRowHeight;
	CGFloat totalH = kSearchHeight + 1 + tableH;

	self.emptyLabel.hidden = !empty;
	self.emptyLabel.frame = NSMakeRect(0, 0, kPanelWidth, tableH);
	self.scrollView.frame = NSMakeRect(0, 0, kPanelWidth, tableH);
	self.column.width = kPanelWidth;
	self.tableView.frame = NSMakeRect(0, 0, kPanelWidth, tableH);
	self.separator.frame = NSMakeRect(0, tableH, kPanelWidth, 1);
	self.searchIcon.frame = NSMakeRect(16, tableH + 1 + (kSearchHeight - 18) / 2.0, 18, 18);
	self.searchField.frame = NSMakeRect(44, tableH + 1 + 6, kPanelWidth - 44 - 14, kSearchHeight - 12);

	NSRect f = self.panel.frame;
	f.origin.y += f.size.height - totalH;
	f.size = NSMakeSize(kPanelWidth, totalH);
	[self.panel setFrame:f display:YES];
}

- (void)applyFilter {
	NSString *query = [self.searchField.stringValue lowercaseString];
	NSMutableArray<NSString *> *tokens = [NSMutableArray array];
	for (NSString *tok in [query componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]) {
		if (tok.length > 0) [tokens addObject:tok];
	}
	NSMutableArray<SwitchRow *> *out = [NSMutableArray array];
	for (SwitchRow *row in self.allRows) {
		if (tokens.count == 0) {
			[out addObject:row];
			continue;
		}
		NSString *haystack = [[NSString stringWithFormat:@"%@ %@", row.title ?: @"", row.cwd ?: @""] lowercaseString];
		BOOL ok = YES;
		for (NSString *tok in tokens) {
			if ([haystack rangeOfString:tok].location == NSNotFound) { ok = NO; break; }
		}
		if (ok) [out addObject:row];
	}
	self.filteredRows = out;
	[self.tableView reloadData];
	[self layoutForRowCount:(NSInteger)out.count];
	if (out.count > 0) {
		[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
		[self.tableView scrollRowToVisible:0];
	}
}

- (void)moveSelection:(NSInteger)delta {
	NSInteger count = (NSInteger)self.filteredRows.count;
	if (count == 0) return;
	NSInteger row = self.tableView.selectedRow;
	if (row < 0) row = 0;
	row += delta;
	if (row < 0) row = 0;
	if (row >= count) row = count - 1;
	[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
	[self.tableView scrollRowToVisible:row];
}

- (void)activateSelected {
	NSInteger row = self.tableView.selectedRow;
	if (row < 0) row = 0;
	if (row >= (NSInteger)self.filteredRows.count) return;
	SwitchRow *r = self.filteredRows[(NSUInteger)row];
	[self.panel orderOut:nil];
	FocusTerminal(r.terminalId);
	self.allRows = @[];
	self.filteredRows = @[];
}

- (void)tableClicked:(id)sender {
	NSInteger row = self.tableView.clickedRow;
	if (row < 0 || row >= (NSInteger)self.filteredRows.count) return;
	[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
	[self activateSelected];
}

// MARK: NSTextField / NSTableView delegates

- (void)controlTextDidChange:(NSNotification *)obj {
	[self applyFilter];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)selector {
	if (selector == @selector(moveUp:)) { [self moveSelection:-1]; return YES; }
	if (selector == @selector(moveDown:)) { [self moveSelection:1]; return YES; }
	if (selector == @selector(insertNewline:)) { [self activateSelected]; return YES; }
	if (selector == @selector(cancelOperation:)) { [self hideAndRestoreFocus]; return YES; }
	return NO;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
	return (NSInteger)self.filteredRows.count;
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
	NSTableCellView *cell = [tableView makeViewWithIdentifier:@"RowCell" owner:self];
	if (!cell) {
		cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, kPanelWidth, kRowHeight)];
		cell.identifier = @"RowCell";
		NSTextField *title = [NSTextField labelWithString:@""];
		title.translatesAutoresizingMaskIntoConstraints = NO;
		title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
		title.textColor = [NSColor labelColor];
		title.lineBreakMode = NSLineBreakByTruncatingTail;
		title.maximumNumberOfLines = 1;
		title.tag = 1;
		[cell addSubview:title];
		cell.textField = title;

		NSTextField *sub = [NSTextField labelWithString:@""];
		sub.translatesAutoresizingMaskIntoConstraints = NO;
		sub.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
		sub.textColor = [NSColor secondaryLabelColor];
		sub.lineBreakMode = NSLineBreakByTruncatingMiddle;
		sub.maximumNumberOfLines = 1;
		sub.tag = 2;
		[cell addSubview:sub];

		[NSLayoutConstraint activateConstraints:@[
			[title.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:14],
			[title.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-14],
			[title.topAnchor constraintEqualToAnchor:cell.topAnchor constant:6],
			[sub.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:14],
			[sub.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-14],
			[sub.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:2],
		]];
	}
	SwitchRow *r = self.filteredRows[(NSUInteger)row];
	NSTextField *title = (NSTextField *)[cell viewWithTag:1];
	NSTextField *sub = (NSTextField *)[cell viewWithTag:2];
	title.stringValue = r.title.length ? r.title : @"(无标题)";
	sub.stringValue = AbbreviateHome(r.cwd);
	return cell;
}

@end

// MARK: - App delegate

@interface AppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property (strong) NSStatusItem *statusItem;
@property (strong) NSMenu *menu;
@property (strong) SwitcherController *switcher;
- (void)toggleSwitcher;
@end

static EventHotKeyRef gHotKeyRef = NULL;

static OSStatus HotKeyPressedHandler(EventHandlerCallRef nextHandler, EventRef event, void *userData) {
	AppDelegate *delegate = (__bridge AppDelegate *)userData;
	dispatch_async(dispatch_get_main_queue(), ^{
		[delegate toggleSwitcher];
	});
	return noErr;
}

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
	self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
	NSImage *img = [NSImage imageWithSystemSymbolName:@"terminal" accessibilityDescription:@"OMP Switchboard"];
	if (img) {
		img.template = YES;
		self.statusItem.button.image = img;
	} else {
		self.statusItem.button.title = @"OMP";
	}
	self.menu = [[NSMenu alloc] init];
	self.menu.delegate = self;
	self.statusItem.menu = self.menu;

	self.switcher = [[SwitcherController alloc] init];
	[self registerHotKey];
}

- (void)registerHotKey {
	EventTypeSpec type = { kEventClassKeyboard, kEventHotKeyPressed };
	InstallEventHandler(GetApplicationEventTarget(), NewEventHandlerUPP(HotKeyPressedHandler), 1, &type, (__bridge void *)self, NULL);
	EventHotKeyID hotKeyID = { .signature = 0x4F4D5053 /* 'OMPS' */, .id = 1 };
	OSStatus status = RegisterEventHotKey(kVK_Space, cmdKey | shiftKey, hotKeyID, GetApplicationEventTarget(), 0, &gHotKeyRef);
	if (status != noErr) {
		NSLog(@"RegisterEventHotKey(⌘⇧Space) failed: %d", (int)status);
	}
}

- (void)toggleSwitcher {
	if (self.switcher.panel.isVisible) {
		[self.switcher hideAndRestoreFocus];
	} else {
		[self.switcher show];
	}
}

- (void)switcherClicked:(id)sender {
	[self.switcher show];
}

- (void)menuWillOpen:(NSMenu *)menu {
	[self rebuildMenu];
}

- (void)focusClicked:(NSMenuItem *)sender {
	NSString *terminalId = sender.representedObject;
	if ([terminalId isKindOfClass:[NSString class]]) FocusTerminal(terminalId);
}

- (void)refreshClicked:(id)sender {
	[self rebuildMenu];
}

- (void)quitClicked:(id)sender {
	[NSApp terminate:nil];
}

- (void)rebuildMenu {
	[self.menu removeAllItems];

	NSMenuItem *openPanel = [[NSMenuItem alloc] initWithTitle:@"打开切换面板" action:@selector(switcherClicked:) keyEquivalent:@" "];
	openPanel.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
	openPanel.target = self;
	[self.menu addItem:openPanel];
	[self.menu addItem:[NSMenuItem separatorItem]];

	NSArray<SwitchRow *> *rows = BuildRows();
	NSUInteger ompCount = 0;
	for (SwitchRow *r in rows) {
		if (r.isOmp) ompCount++;
	}

	NSString *headerTitle = rows.count == 0
		? @"没有 Ghostty 终端"
		: [NSString stringWithFormat:@"%lu 个 OMP 会话 · %lu 个终端", (unsigned long)ompCount, (unsigned long)rows.count];
	NSMenuItem *header = [[NSMenuItem alloc] initWithTitle:headerTitle action:nil keyEquivalent:@""];
	header.enabled = NO;
	[self.menu addItem:header];

	if (rows.count == 0) {
		NSMenuItem *empty = [[NSMenuItem alloc] initWithTitle:@"未发现 Ghostty 终端" action:nil keyEquivalent:@""];
		empty.enabled = NO;
		[self.menu addItem:empty];
	} else {
		for (SwitchRow *r in rows) {
			NSString *cwdName = [r.cwd lastPathComponent];
			NSString *title = [NSString stringWithFormat:@"%@  ·  %@", r.title.length ? r.title : @"(无标题)", cwdName];
			NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(focusClicked:) keyEquivalent:@""];
			item.target = self;
			item.toolTip = r.cwd;
			item.representedObject = r.terminalId;
			[self.menu addItem:item];
		}
	}

	[self.menu addItem:[NSMenuItem separatorItem]];
	NSMenuItem *refresh = [[NSMenuItem alloc] initWithTitle:@"刷新" action:@selector(refreshClicked:) keyEquivalent:@"r"];
	refresh.target = self;
	[self.menu addItem:refresh];
	NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"退出 OMP Switchboard" action:@selector(quitClicked:) keyEquivalent:@"q"];
	quit.target = self;
	[self.menu addItem:quit];
}

@end

int main(int argc, const char *argv[]) {
	@autoreleasepool {
		if (argc > 1 && strcmp(argv[1], "--dump") == 0) {
			NSArray<SwitchRow *> *rows = BuildRows();
			for (SwitchRow *r in rows) {
				printf("%s %s | %s | %s\n", r.isOmp ? "[omp]" : "[term]", r.title.UTF8String, r.cwd.UTF8String, r.terminalId.UTF8String);
			}
			return 0;
		}
		if (argc > 2 && strcmp(argv[1], "--focus") == 0) {
			FocusTerminal([NSString stringWithUTF8String:argv[2]]);
			return 0;
		}

		NSApplication *app = [NSApplication sharedApplication];
		[app setActivationPolicy:NSApplicationActivationPolicyAccessory];
		AppDelegate *delegate = [[AppDelegate alloc] init];
		app.delegate = delegate;
		[app run];
	}
	return 0;
}
