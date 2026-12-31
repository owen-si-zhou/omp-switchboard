/**
 * OMP Switchboard — extension registry writer.
 *
 * When an interactive omp session starts, switches, or shuts down, write/update
 * a small JSON descriptor under ~/.omp/switchboard/registry/ so an external
 * menu-bar app can list live sessions and focus the matching Ghostty terminal.
 *
 * Uses only Node/Bun stdlib + pi.exec; never throws into the host.
 */
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";

const REGISTRY_DIR = path.join(os.homedir(), ".omp", "switchboard", "registry");
const TTY_RE = /^(ttys\d+|pts\/\d+|ttyp\d+)$/;

type Entry = {
	sessionId: string;
	pid: number | null;
	tty: string | null;
	cwd: string;
	sessionFile: string | null;
	title: string | null;
	startedAt: string;
	endedAt: string | null;
};

async function detectTty(pi: ExtensionAPI): Promise<string | null> {
	const accept = (raw: string | undefined | null): string | null => {
		const t = (raw ?? "").trim();
		return TTY_RE.test(t) ? t : null;
	};
	// 1) fd 0 of the omp process is the controlling terminal in interactive mode.
	try {
		const r = await pi.exec("lsof", ["-a", "-p", String(process.pid), "-d", "0", "-Fn"], {});
		for (const line of (r.stdout || "").split("\n")) {
			if (line.startsWith("n/dev/")) return accept(path.basename(line.slice(2)));
		}
	} catch {}
	// 2) /dev/tty resolves to the controlling terminal when one exists.
	try {
		const t = accept(path.basename(fs.realpathSync("/dev/tty")));
		if (t) return t;
	} catch {}
	// 3) ps -o tty= as a last resort.
	try {
		const r = await pi.exec("ps", ["-p", String(process.pid), "-o", "tty="], {});
		const t = accept((r.stdout || "").trim());
		if (t) return t;
	} catch {}
	return null;
}

function logErr(msg: string): void {
	try {
		fs.mkdirSync(REGISTRY_DIR, { recursive: true });
		fs.appendFileSync(path.join(os.homedir(), ".omp", "switchboard", "extension.log"), `${new Date().toISOString()} [${process.pid}] ${msg}\n`);
	} catch {}
}

function writeEntry(entry: Entry): void {
	try {
		fs.mkdirSync(REGISTRY_DIR, { recursive: true });
		const file = path.join(REGISTRY_DIR, `${entry.sessionId}.json`);
		const tmp = `${file}.${process.pid}.tmp`;
		fs.writeFileSync(tmp, JSON.stringify(entry));
		fs.renameSync(tmp, file);
	} catch (e) {
		logErr(`write error: ${String(e)}`);
	}
}

function markEnded(sessionId: string): void {
	try {
		const file = path.join(REGISTRY_DIR, `${sessionId}.json`);
		const cur = JSON.parse(fs.readFileSync(file, "utf8")) as Entry;
		cur.endedAt = new Date().toISOString();
		const tmp = `${file}.${process.pid}.tmp`;
		fs.writeFileSync(tmp, JSON.stringify(cur));
		fs.renameSync(tmp, file);
	} catch (e) {
		logErr(`markEnded error: ${String(e)}`);
	}
}

export default function switchboard(pi: ExtensionAPI) {
	// Only main interactive sessions register; subagents share the parent tty
	// and would create duplicate entries.
	let tty: string | null = null;
	let registeredId: string | null = null;

	async function register(ctx: ExtensionContext) {
		if (ctx?.agent && ctx.agent.kind !== "main") return;
		const sessionId = ctx?.sessionManager?.getSessionId?.();
		if (!sessionId) {
			logErr("register: no sessionId");
			return;
		}
		if (tty === null) tty = await detectTty(pi);
		if (!tty) {
			logErr("register: tty not detected, skipping");
			return;
		}
		const sessionFile = ctx?.sessionManager?.getSessionFile?.() ?? null;
		let title: string | null = null;
		try {
			title = pi.getSessionName?.() ?? null;
		} catch {}
		writeEntry({
			sessionId,
			pid: process.pid,
			tty,
			cwd: ctx?.cwd ?? process.cwd(),
			sessionFile,
			title,
			startedAt: new Date().toISOString(),
			endedAt: null,
		});
		registeredId = sessionId;
	}

	pi.on("session_start", async (_event, ctx) => {
		try {
			await register(ctx);
		} catch (e) {
			logErr(`session_start: ${String(e)}`);
		}
	});

	pi.on("session_switch", async (_event, ctx) => {
		try {
			const newId = ctx?.sessionManager?.getSessionId?.();
			if (registeredId && registeredId !== newId) {
				markEnded(registeredId);
			}
			await register(ctx);
		} catch (e) {
			logErr(`session_switch: ${String(e)}`);
		}
	});

	pi.on("session_shutdown", () => {
		try {
			if (registeredId) markEnded(registeredId);
		} catch (e) {
			logErr(`session_shutdown: ${String(e)}`);
		}
	});
}
