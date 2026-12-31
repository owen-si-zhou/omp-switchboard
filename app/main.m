// OMP Switchboard — menu-bar app for macOS (Objective-C / AppKit)
// Lists live Ghostty terminals joined with omp session registry entries and
// focuses the chosen terminal via Ghostty's AppleScript interface.
// Global hotkey ⌘⇧O opens a Spotlight-style switcher panel.
// Build: ./build.sh

#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <QuartzCore/QuartzCore.h>
#import <libproc.h>

static NSString *const kAppGhostty = @"com.mitchellh.ghostty";
static NSString *const kAppITerm = @"com.googlecode.iterm2";
static NSString *const kAppTerminal = @"com.apple.Terminal";
static NSString *const kRowSep = @"@@ROW@@";
static NSString *const kFieldSep = @"@@FLD@@";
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

static BOOL AppRunning(NSString *bundleID) {
	for (NSRunningApplication *app in [[NSWorkspace sharedWorkspace] runningApplications]) {
		if ([app.bundleIdentifier isEqualToString:bundleID]) return YES;
	}
	return NO;
}

static NSString *AppDisplayName(NSString *bundleID) {
	if ([bundleID isEqualToString:kAppGhostty]) return @"Ghostty";
	if ([bundleID isEqualToString:kAppITerm]) return @"iTerm2";
	if ([bundleID isEqualToString:kAppTerminal]) return @"Terminal";
	if (bundleID.length == 0) return @"";
	for (NSRunningApplication *app in [[NSWorkspace sharedWorkspace] runningApplications]) {
		if ([app.bundleIdentifier isEqualToString:bundleID]) {
			NSString *n = app.localizedName;
			if (n.length) return n;
			break;
		}
	}
	return bundleID;
}

static NSString *RunShell(NSString *command) {
	NSTask *task = [[NSTask alloc] init];
	task.launchPath = @"/bin/sh";
	task.arguments = @[@"-c", command];
	NSPipe *pipe = [NSPipe pipe];
	task.standardOutput = pipe;
	task.standardError = [NSPipe pipe];
	@try {
		[task launch];
		[task waitUntilExit];
	} @catch (NSException *e) {
		return nil;
	}
	NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
	if (data.length == 0) return nil;
	return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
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
	if (!AppRunning(kAppGhostty)) return @[];
	NSDictionary *err = nil;
	NSString *out = RunAppleScript(kGhosttyListScript, &err);
	if (out.length == 0) return @[];
	NSMutableArray *result = [NSMutableArray array];
	for (NSString *line in [out componentsSeparatedByString:kRowSep]) {
		if (line.length == 0) continue;
		NSArray *parts = [line componentsSeparatedByString:kFieldSep];
		if (parts.count < 5) continue;
		[result addObject:@{
			@"app": kAppGhostty,
			@"id": parts[0],
			@"tty": parts[1],
			@"pid": @([parts[2] integerValue]),
			@"name": parts[3],
			@"cwd": parts[4],
		}];
	}
	return result;
}

// iTerm2: window name holds the active session title. Session tty is the
// stable handle; focus with `select`.
static NSString *const kITermListScript =
	@"tell application \"iTerm\"\n"
	 @"set out to \"\"\n"
	 @"set d1 to \"@@ROW@@\"\n"
	 @"set d2 to \"@@FLD@@\"\n"
	 @"repeat with w in windows\n"
	 @"set wn to (name of w) as text\n"
	 @"repeat with t in tabs of w\n"
	 @"repeat with s in sessions of t\n"
	 @"set out to out & (id of s) & d2 & (tty of s) & d2 & wn & d1\n"
	 @"end repeat\n"
	 @"end repeat\n"
	 @"end repeat\n"
	 @"end tell\n"
	 @"return out\n";

static NSArray<NSDictionary *> *ListITermTerminals(void) {
	if (!AppRunning(kAppITerm)) return @[];
	NSDictionary *err = nil;
	NSString *out = RunAppleScript(kITermListScript, &err);
	if (out.length == 0) return @[];
	NSMutableArray *result = [NSMutableArray array];
	for (NSString *line in [out componentsSeparatedByString:kRowSep]) {
		if (line.length == 0) continue;
		NSArray *parts = [line componentsSeparatedByString:kFieldSep];
		if (parts.count < 3) continue;
		[result addObject:@{
			@"app": kAppITerm,
			@"id": parts[0],
			@"tty": parts[1],
			@"name": parts[2],
			@"cwd": @"",
		}];
	}
	return result;
}

// Apple Terminal: tabs carry tty + selected; window carries id + title.
static NSString *const kTerminalListScript =
	@"tell application \"Terminal\"\n"
	 @"set out to \"\"\n"
	 @"set d1 to \"@@ROW@@\"\n"
	 @"set d2 to \"@@FLD@@\"\n"
	 @"repeat with w in windows\n"
	 @"set wid to (id of w) as text\n"
	 @"set wn to (name of w) as text\n"
	 @"repeat with t in tabs of w\n"
	 @"set out to out & wid & \"@\" & (tty of t) & d2 & wid & d2 & (tty of t) & d2 & wn & d1\n"
	 @"end repeat\n"
	 @"end repeat\n"
	 @"end tell\n"
	 @"return out\n";

static NSArray<NSDictionary *> *ListAppleTerminalWindows(void) {
	if (!AppRunning(kAppTerminal)) return @[];
	NSDictionary *err = nil;
	NSString *out = RunAppleScript(kTerminalListScript, &err);
	if (out.length == 0) return @[];
	NSMutableArray *result = [NSMutableArray array];
	for (NSString *line in [out componentsSeparatedByString:kRowSep]) {
		if (line.length == 0) continue;
		NSArray *parts = [line componentsSeparatedByString:kFieldSep];
		if (parts.count < 4) continue;
		[result addObject:@{
			@"app": kAppTerminal,
			@"id": parts[0],
			@"tty": parts[2],
			@"win": parts[1],
			@"name": parts[3],
			@"cwd": @"",
		}];
	}
	return result;
}

// Resolve the foreground process pid + cwd for a tty when the terminal's
// AppleScript dictionary does not expose them.
static NSInteger PidForTTY(NSString *ttyPath) {
	NSString *tty = [ttyPath lastPathComponent];
	if (tty.length == 0) return 0;
	NSString *out = RunShell([NSString stringWithFormat:@"ps -t %@ -o pid= | head -1", tty]);
	return out.integerValue;
}

static NSString *CwdForPID(NSInteger pid) {
	if (pid <= 0) return @"";
	NSString *out = RunShell([NSString stringWithFormat:@"lsof -a -p %ld -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1", (long)pid]);
	return [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

static NSArray<NSDictionary *> *LoadRegistry(void);

// Walk the process tree from a tty's foreground process up to the owning GUI
// app. This is the generic fallback for terminals without an AppleScript
// dictionary (Warp, Alacritty, Kitty, WezTerm, ...).
static NSDictionary *TerminalAppForTTY(NSString *ttyPath) {
	NSString *tty = [ttyPath lastPathComponent];
	if (tty.length == 0) return nil;
	NSString *out = RunShell([NSString stringWithFormat:@"ps -t %@ -o pid= | head -1", tty]);
	pid_t pid = (pid_t)out.integerValue;
	if (pid <= 1) return nil;
	NSArray<NSRunningApplication *> *apps = [[NSWorkspace sharedWorkspace] runningApplications];
	for (int depth = 0; depth < 12 && pid > 1; depth++) {
		for (NSRunningApplication *app in apps) {
			if (app.processIdentifier == pid && app.bundleIdentifier) {
				return @{ @"pid": @(pid), @"bundleId": app.bundleIdentifier };
			}
		}
		NSString *pout = RunShell([NSString stringWithFormat:@"ps -p %d -o ppid=", pid]);
		pid_t ppid = (pid_t)pout.integerValue;
		if (ppid == pid || ppid <= 1) break;
		pid = ppid;
	}
	return nil;
}

static NSArray<NSDictionary *> *ListAllTerminals(void) {
	NSMutableArray<NSDictionary *> *all = [NSMutableArray array];
	[all addObjectsFromArray:ListGhosttyTerminals()];
	[all addObjectsFromArray:ListITermTerminals()];
	[all addObjectsFromArray:ListAppleTerminalWindows()];

	// Supplement: live omp sessions registered on ttys that the AppleScript
	// enumerations above did not cover (any other terminal app).
	NSMutableSet<NSString *> *covered = [NSMutableSet set];
	for (NSDictionary *t in all) {
		NSString *tty = t[@"tty"];
		if ([tty isKindOfClass:[NSString class]] && tty.length) [covered addObject:[tty lastPathComponent]];
	}
	for (NSDictionary *e in LoadRegistry()) {
		if (e[@"endedAt"] != nil && e[@"endedAt"] != [NSNull null]) continue;
		NSString *tty = e[@"tty"];
		if (![tty isKindOfClass:[NSString class]] || tty.length == 0) continue;
		if ([covered containsObject:tty]) continue;
		NSString *ttyPath = [@"/dev/" stringByAppendingString:tty];
		NSDictionary *app = TerminalAppForTTY(ttyPath);
		if (!app) continue;
		[covered addObject:tty];
		[all addObject:@{
			@"app": app[@"bundleId"],
			@"id": ttyPath,
			@"tty": ttyPath,
			@"pid": e[@"pid"] ?: @0,
			@"name": @"",
			@"cwd": e[@"cwd"] ?: @"",
		}];
	}
	return all;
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
@property (nonatomic, copy) NSString *app;
@property (nonatomic, copy) NSString *terminalId;
@property (nonatomic, copy) NSString *tty;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *cwd;
@property (nonatomic, assign) BOOL isOmp;
@end
@implementation SwitchRow
@end

static NSArray<SwitchRow *> *BuildRows(void) {
	NSArray<NSDictionary *> *terminals = ListAllTerminals();
	NSArray<NSDictionary *> *registry = LoadRegistry();
	NSMutableArray<SwitchRow *> *rows = [NSMutableArray array];
	for (NSDictionary *term in terminals) {
		NSString *tty = term[@"tty"];
		NSString *ttyBase = [tty lastPathComponent];
		NSInteger pid = [term[@"pid"] integerValue];
		if (pid <= 0) pid = PidForTTY(tty);
		NSDictionary *reg = nil;
		// 1) live entry whose pid is the terminal's foreground process (exact).
		for (NSDictionary *e in registry) {
			if (e[@"endedAt"] != nil && e[@"endedAt"] != [NSNull null]) continue;
			if ([e[@"pid"] isKindOfClass:[NSNumber class]] && [e[@"pid"] longLongValue] == pid) { reg = e; break; }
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
		NSString *procPath = ProcessPath((int)pid);
		BOOL isOmp = reg != nil || termSession != nil || (procPath && [procPath hasSuffix:@"/omp"]);

		NSString *title = nil;
		if ([reg[@"title"] isKindOfClass:[NSString class]] && [reg[@"title"] length] > 0) title = reg[@"title"];
		if (!title) {
			NSString *sessionFile = [reg[@"sessionFile"] isKindOfClass:[NSString class]] ? reg[@"sessionFile"] : termSession[@"sessionFile"];
			title = ReadSessionTitle(sessionFile);
		}
		if (title.length == 0) title = CleanTitle(term[@"name"]);
		NSString *cwd = [reg[@"cwd"] isKindOfClass:[NSString class]] ? reg[@"cwd"] : termSession[@"cwd"];
		if (cwd.length == 0) cwd = [term[@"cwd"] length] ? term[@"cwd"] : CwdForPID(pid);
		if (title.length == 0) title = [cwd lastPathComponent];
		if (title.length == 0) title = @"(无标题)";

		SwitchRow *row = [[SwitchRow alloc] init];
		row.app = term[@"app"] ?: @"";
		row.terminalId = term[@"id"] ?: @"";
		row.tty = tty ?: @"";
		row.title = CleanTitle(title ?: @"") ?: @"";
		row.cwd = cwd ?: @"";
		row.isOmp = isOmp;
		[rows addObject:row];
	}
	return rows;
}

// Activate the owning app and raise the window whose title best matches
// `title`. Used for terminals with no AppleScript focus interface.
static void FocusGenericApp(NSString *bundleID, NSString *title, NSString *ttyPath) {
	NSRunningApplication *target = nil;
	for (NSRunningApplication *cand in [[NSWorkspace sharedWorkspace] runningApplications]) {
		if ([cand.bundleIdentifier isEqualToString:bundleID]) { target = cand; break; }
	}
	if (!target) return;
	[target activateWithOptions:0];

	AXUIElementRef axApp = AXUIElementCreateApplication(target.processIdentifier);
	if (!axApp) return;
	CFTypeRef windowsVal = NULL;
	if (AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute, &windowsVal) == kAXErrorSuccess && windowsVal) {
		CFArrayRef windows = (CFArrayRef)windowsVal;
		CFIndex count = CFArrayGetCount(windows);
		AXUIElementRef best = NULL;
		CGFloat bestScore = -1;
		NSString *needle = CleanTitle(title ?: @"");
		for (CFIndex i = 0; i < count; i++) {
			AXUIElementRef win = (AXUIElementRef)CFArrayGetValueAtIndex(windows, i);
			CFTypeRef t = NULL;
			NSString *wtitle = nil;
			if (AXUIElementCopyAttributeValue(win, kAXTitleAttribute, &t) == kAXErrorSuccess && t) {
				wtitle = [NSString stringWithString:(__bridge NSString *)t];
				CFRelease(t);
			}
			CGFloat score = 0;
			if (wtitle.length && needle.length) {
				if ([wtitle isEqualToString:needle]) score = 100;
				else if ([wtitle rangeOfString:needle].location != NSNotFound) score = 50;
			}
			if (score > bestScore) { bestScore = score; best = win; }
		}
		if (best) {
			AXUIElementSetAttributeValue(best, kAXMainAttribute, kCFBooleanTrue);
			AXUIElementPerformAction(best, kAXRaiseAction);
		}
		CFRelease(windowsVal);
	}
	CFRelease(axApp);
}

static void FocusTerminal(NSString *app, NSString *terminalId, NSString *ttyPath, NSString *title) {
	NSString *escapedId = [terminalId stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
	NSString *escapedTty = [ttyPath stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
	NSString *source = nil;
	if ([app isEqualToString:kAppGhostty]) {
		// activate 让 Ghostty 成为 active app 并拿到键盘焦点；只 focus terminal 只会把窗口前置。
		source = [NSString stringWithFormat:
			@"tell application \"Ghostty\"\n"
			 @"activate\n"
			 @"focus terminal id \"%@\"\n"
			 @"end tell", escapedId];
	} else if ([app isEqualToString:kAppITerm]) {
		source = [NSString stringWithFormat:
			@"tell application \"iTerm\"\n"
			 @"activate\n"
			 @"repeat with w in windows\n"
			 @"repeat with t in tabs of w\n"
			 @"repeat with s in sessions of t\n"
			 @"if (id of s) is \"%@\" then\n"
			 @"select s\n"
			 @"return\n"
			 @"end if\n"
			 @"end repeat\n"
			 @"end repeat\n"
			 @"end repeat\n"
			 @"end tell", escapedId];
	} else if ([app isEqualToString:kAppTerminal]) {
		// terminalId is "<windowId>@<tty>": select the tab by its tty.
		source = [NSString stringWithFormat:
			@"tell application \"Terminal\"\n"
			 @"activate\n"
			 @"repeat with w in windows\n"
			 @"repeat with t in tabs of w\n"
			 @"if (tty of t) is \"%@\" then\n"
			 @"set selected tab of w to t\n"
			 @"set frontmost of w to true\n"
			 @"return\n"
			 @"end if\n"
			 @"end repeat\n"
			 @"end repeat\n"
			 @"end tell", escapedTty];
	} else {
		// Generic fallback: activate the owning app, then raise the AX window
		// whose title contains the row's session title.
		FocusGenericApp(app, title, ttyPath);
		return;
	}
	NSDictionary *err = nil;
	RunAppleScript(source, &err);
	if (err) NSLog(@"focus failed (%@): %@", app, err);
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
@property (nonatomic, assign) NSInteger animationGeneration;
@property (nonatomic, assign) BOOL firstLoad;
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
	self.animationGeneration += 1;
	self.previousApp = [[NSWorkspace sharedWorkspace] frontmostApplication];
	self.firstLoad = YES;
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

	[self layoutForRowCount:0 animated:NO];
	NSRect f = self.panel.frame;
	CGFloat topY = screen.frame.origin.y + screen.frame.size.height * 0.80;
	f.origin.y = topY - f.size.height;
	f.origin.x = round(screen.frame.origin.x + (screen.frame.size.width - f.size.width) / 2.0);
	// Set alpha before ordering front so the first frame is transparent.
	self.panel.alphaValue = 0.0;
	[self.panel setFrame:f display:NO];

	[NSApp activateIgnoringOtherApps:YES];
	[self.panel makeKeyAndOrderFront:nil];
	[self.panel makeFirstResponder:self.searchField];

	// Spotlight-style entrance: fade in + slight scale-up (0.94 → 1.0).
	[NSAnimationContext beginGrouping];
	[NSAnimationContext currentContext].duration = 0.18;
	[NSAnimationContext currentContext].timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.3 :1.0];
	self.panel.animator.alphaValue = 1.0;
	[NSAnimationContext endGrouping];
	[self playScaleAnimationFrom:0.94 to:1.0 duration:0.18 key:@"spotlightAppear" easeIn:NO];

	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSArray<SwitchRow *> *rows = BuildRows();
		dispatch_async(dispatch_get_main_queue(), ^{
			if (!self.panel.isVisible) return;
			self.allRows = rows;
			[self applyFilter];
		});
	});
}

// Spotlight-style dismissal: fade out + slight shrink, then order out.
- (void)hideAnimated {
	self.animationGeneration += 1;
	NSInteger generation = self.animationGeneration;
	if (!self.panel.isVisible) {
		self.allRows = @[];
		self.filteredRows = @[];
		return;
	}
	[NSAnimationContext beginGrouping];
	[NSAnimationContext currentContext].duration = 0.12;
	[NSAnimationContext currentContext].timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
	self.panel.animator.alphaValue = 0.0;
	[NSAnimationContext endGrouping];
	[self playScaleAnimationFrom:1.0 to:0.96 duration:0.12 key:@"spotlightDismiss" easeIn:YES];

	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.13 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		if (generation != self.animationGeneration) return;
		[self.panel orderOut:nil];
		self.panel.alphaValue = 1.0;
		self.allRows = @[];
		self.filteredRows = @[];
	});
}

- (void)hideAndRestoreFocus {
	[self hideAnimated];
	NSRunningApplication *prev = self.previousApp;
	if (prev && !prev.terminated) {
		[prev activateWithOptions:0];
	}
}

// Popular a scale animation on the panel's content layer around its center.
- (void)playScaleAnimationFrom:(CGFloat)from to:(CGFloat)to duration:(CFTimeInterval)duration key:(NSString *)key easeIn:(BOOL)easeIn {
	CALayer *layer = self.effectView.layer;
	if (!layer) return;
	layer.anchorPoint = CGPointMake(0.5, 0.5);
	layer.position = CGPointMake(self.effectView.bounds.size.width / 2.0, self.effectView.bounds.size.height / 2.0);
	CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
	scale.fromValue = @(from);
	scale.toValue = @(to);
	scale.duration = duration;
	scale.timingFunction = easeIn
		? [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn]
		: [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.3 :1.0];
	scale.removedOnCompletion = YES;
	[layer addAnimation:scale forKey:key];
}

- (void)layoutForRowCount:(NSInteger)count {
	[self layoutForRowCount:count animated:NO];
}

- (void)layoutForRowCount:(NSInteger)count animated:(BOOL)animated {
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
	if (animated) {
		[NSAnimationContext beginGrouping];
		[NSAnimationContext currentContext].duration = 0.12;
		[NSAnimationContext currentContext].timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
		[self.panel.animator setFrame:f display:YES];
		[NSAnimationContext endGrouping];
	} else {
		[self.panel setFrame:f display:YES];
	}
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
		NSString *haystack = [[NSString stringWithFormat:@"%@ %@ %@", row.title ?: @"", row.cwd ?: @"", AppDisplayName(row.app)] lowercaseString];
		BOOL ok = YES;
		for (NSString *tok in tokens) {
			if ([haystack rangeOfString:tok].location == NSNotFound) { ok = NO; break; }
		}
		if (ok) [out addObject:row];
	}
	self.filteredRows = out;
	[self.tableView reloadData];
	[self layoutForRowCount:(NSInteger)out.count animated:!self.firstLoad];
	self.firstLoad = NO;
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
	FocusTerminal(r.app, r.terminalId, r.tty, r.title);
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
	NSString *cwdText = AbbreviateHome(r.cwd);
	NSString *appName = AppDisplayName(r.app);
	sub.stringValue = cwdText.length ? [NSString stringWithFormat:@"%@  ·  %@", cwdText, appName] : appName;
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
	SwitchRow *r = sender.representedObject;
	if ([r isKindOfClass:[SwitchRow class]]) FocusTerminal(r.app, r.terminalId, r.tty, r.title);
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
		? @"没有终端窗口"
		: [NSString stringWithFormat:@"%lu 个 OMP 会话 · %lu 个终端", (unsigned long)ompCount, (unsigned long)rows.count];
	NSMenuItem *header = [[NSMenuItem alloc] initWithTitle:headerTitle action:nil keyEquivalent:@""];
	header.enabled = NO;
	[self.menu addItem:header];

	if (rows.count == 0) {
		NSMenuItem *empty = [[NSMenuItem alloc] initWithTitle:@"未发现终端窗口" action:nil keyEquivalent:@""];
		empty.enabled = NO;
		[self.menu addItem:empty];
	} else {
		for (SwitchRow *r in rows) {
			NSString *cwdName = [r.cwd lastPathComponent];
			NSString *appName = AppDisplayName(r.app);
			NSString *title = [NSString stringWithFormat:@"%@  ·  %@  ·  %@", r.title.length ? r.title : @"(无标题)", cwdName, appName];
			NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(focusClicked:) keyEquivalent:@""];
			item.target = self;
			item.toolTip = r.cwd;
			item.representedObject = r;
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
				printf("%s [%s] %s | %s | %s | %s\n", r.isOmp ? "[omp]" : "[term]", r.app.UTF8String, r.title.UTF8String, r.cwd.UTF8String, r.terminalId.UTF8String, r.tty.UTF8String);
			}
			return 0;
		}
		if (argc > 4 && strcmp(argv[1], "--focus") == 0) {
			FocusTerminal([NSString stringWithUTF8String:argv[2]], [NSString stringWithUTF8String:argv[3]], [NSString stringWithUTF8String:argv[4]], argc > 5 ? [NSString stringWithUTF8String:argv[5]] : @"");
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
