import type { Plugin } from "@kilocode/plugin"
import { execFile } from "node:child_process"
import fs from "node:fs"
import os from "node:os"
import path from "node:path"
import { promisify } from "node:util"

const execFileAsync = promisify(execFile)

const CLEANUP_EVENTS = new Set(["session.idle", "session.deleted", "session.error"])
const SAFE_SESSION_ID = /^[A-Za-z0-9._-]+$/
const ORPHAN_COMMAND_PATTERN = /Google Chrome for Testing|chrome-headless-shell|@playwright\/mcp|playwright\/driver/
const REAP_TIMEOUT_MS = 5000

type EventLike = {
  type?: unknown
  properties?: {
    sessionID?: unknown
    info?: {
      id?: unknown
    }
  }
}

function validSessionID(value: unknown): string | undefined {
  if (typeof value !== "string") return undefined
  if (value === "." || value === "..") return undefined
  return SAFE_SESSION_ID.test(value) ? value : undefined
}

function extractSessionID(event: EventLike | undefined): string | undefined {
  return validSessionID(event?.properties?.sessionID) ?? validSessionID(event?.properties?.info?.id)
}

function resolveReaperBinary(): string {
  const candidates: string[] = []
  try {
    const username = os.userInfo().username || process.env.USER
    if (username) {
      candidates.push(path.join("/etc/profiles/per-user", username, "bin", "agent-reap-orphans"))
    }
  } catch {
    if (process.env.USER) {
      candidates.push(path.join("/etc/profiles/per-user", process.env.USER, "bin", "agent-reap-orphans"))
    }
  }

  const homeDir = os.homedir()
  if (homeDir) {
    candidates.push(path.join(homeDir, ".nix-profile", "bin", "agent-reap-orphans"))
  }

  for (const candidate of candidates) {
    try {
      fs.accessSync(candidate, fs.constants.X_OK)
      return candidate
    } catch {
      // Try next candidate path.
    }
  }

  return "agent-reap-orphans"
}

async function terminatePid(pid: number): Promise<void> {
  if (!Number.isInteger(pid) || pid <= 1 || pid === process.pid || pid === process.ppid) return
  try {
    await execFileAsync("/usr/bin/pkill", ["-TERM", "-P", String(pid)], { timeout: REAP_TIMEOUT_MS })
  } catch {
    // Ignore when no children match or pkill exits non-zero.
  }
  try {
    process.kill(pid, "SIGTERM")
  } catch {
    // Process may have already exited.
  }
}

async function reapSessionPidfile(uid: number, sessionID: string): Promise<void> {
  const procDir = `/tmp/agent-procs-${uid}`
  const pidfile = path.join(procDir, `${sessionID}.pids`)
  try {
    const dirStat = fs.lstatSync(procDir)
    if (!dirStat.isDirectory() || dirStat.isSymbolicLink() || dirStat.uid !== uid) return

    const fileStat = fs.lstatSync(pidfile)
    if (!fileStat.isFile() || fileStat.isSymbolicLink() || fileStat.uid !== uid) return

    const lines = fs.readFileSync(pidfile, "utf8").split(/\r?\n/)
    for (const rawLine of lines) {
      const trimmed = rawLine.trim()
      if (!/^\d+$/.test(trimmed)) continue
      const pid = Number.parseInt(trimmed, 10)
      try {
        await execFileAsync("/bin/ps", ["-u", String(uid), "-p", String(pid)], { timeout: REAP_TIMEOUT_MS })
        await terminatePid(pid)
      } catch {
        // PID is not running for this user.
      }
    }

    fs.rmSync(pidfile, { force: true })
  } catch {
    // Pidfile missing or inaccessible; nothing to clean up.
  }
}

async function fallbackReap(sessionID?: string): Promise<void> {
  const uid = typeof process.getuid === "function" ? process.getuid() : undefined
  if (uid === undefined) return

  if (sessionID) {
    await reapSessionPidfile(uid, sessionID)
  }

  try {
    const { stdout } = await execFileAsync("/bin/ps", ["-u", String(uid), "-o", "pid=,ppid=,command="], {
      timeout: REAP_TIMEOUT_MS,
    })
    for (const line of stdout.split(/\r?\n/)) {
      const match = line.trim().match(/^(\d+)\s+(\d+)\s+(.*)$/)
      if (!match) continue
      const pid = Number.parseInt(match[1]!, 10)
      const ppid = Number.parseInt(match[2]!, 10)
      const command = match[3] ?? ""
      if (ppid !== 1 || !ORPHAN_COMMAND_PATTERN.test(command)) continue
      await terminatePid(pid)
    }
  } catch {
    // Best-effort fallback; never disrupt Kilo runtime.
  }
}

let inflight: Promise<void> | undefined

function reap(sessionID?: string): Promise<void> {
  if (inflight) return inflight

  inflight = (async () => {
    const args = sessionID ? ["--session", sessionID] : []
    try {
      await execFileAsync(resolveReaperBinary(), args, { timeout: REAP_TIMEOUT_MS })
    } catch {
      await fallbackReap(sessionID)
    }
  })()
    .catch(() => {
      // Never propagate cleanup errors to the Kilo event bus.
    })
    .finally(() => {
      inflight = undefined
    })

  return inflight
}

const server: Plugin = async () => {
  process.once("beforeExit", () => {
    void reap()
  })

  return {
    event: async ({ event }) => {
      const payload = event as EventLike | undefined
      if (typeof payload?.type !== "string" || !CLEANUP_EVENTS.has(payload.type)) return
      await reap(extractSessionID(payload))
    },
  }
}

export default {
  id: "kilo.process-cleanup",
  server,
}
