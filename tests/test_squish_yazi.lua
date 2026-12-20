#!/usr/bin/env luajit
-- Self-check for squish.yazi/main.lua. Loads the plugin with stubbed yazi
-- globals and drives every entry action. build/extract run the REAL squish
-- scripts (no FUSE needed); mount/unmount/unmount-tracked run dry so command
-- strings are asserted without needing a real mount.

local script = arg[0] or "tests/test_squish_yazi.lua"
local tests_dir = script:match("(.*)/") or "."
do
  local h = io.popen("cd " .. tests_dir .. " && pwd")
  tests_dir = h:read("*l"); h:close()
end
local ROOT = tests_dir .. "/.."
local SRC = ROOT .. "/src"
local YAZI = ROOT .. "/squish.yazi"

local fails = 0
local function assert(cond, msg)
  if cond then
    print("ok: " .. msg)
  else
    print("FAIL: " .. msg)
    fails = fails + 1
  end
end

local function shquote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

-- The suite runs the real scripts, which need a writable lock/tracker root. Inheriting the
-- caller's XDG_RUNTIME_DIR made `make test` pass in a login session and fail wherever that
-- directory is read-only (sandbox, CI, cron) — and the failure blamed a busy archive.
local RUNTIME = os.tmpname()
os.remove(RUNTIME)
os.execute("mkdir -p " .. shquote(RUNTIME))
local ENV_PREFIX = "XDG_RUNTIME_DIR=" .. shquote(RUNTIME) .. " "

-- ── yazi runtime stubs ───────────────────────────────────────────────────────
local NOTIFS = {}
local LEVELS = {}
local EMITS = {}
local TASKS = {}
local DRY = false
local RECORDED = {}
local FAKE_POPEN
local FAKE_STATUS
-- build-pick asks two questions in sequence; suites answer them from a queue.
local FAKE_INPUTS
-- Live-cancel fixtures: FAKE_CHILD replaces the spawned child with a canned
-- queue; CANCEL_AT makes scope:cancelled() true from that call onward;
-- FAKE_TERMINATE is terminate()'s canned return (nil -> true).
local FAKE_CHILD, FAKE_TERMINATE, CANCEL_AT
local TERMINATED, cancel_calls = 0, 0

ya = {
  sync = function(fn) return fn end,
  notify = function(t)
    NOTIFS[#NOTIFS + 1] = t.content
    LEVELS[#LEVELS + 1] = t.level
  end,
  emit = function(event) EMITS[#EMITS + 1] = event end,
  quote = shquote,
  input = function()
    if FAKE_INPUTS then
      return table.remove(FAKE_INPUTS, 1) or "", 1
    end
    return "/tmp/extract_pick_dir", 1
  end,
  which = function() return 1 end,
  -- One record per spawned task: name, the ordered progress descriptors, log
  -- lines, and succeed/fail calls. `seq` entries keep the workload-before-
  -- processed order the gauge contract requires.
  task = function(kind, opts)
    local scope = opts and opts.scope
    if scope then scope.__destructed = true end -- mlua take: consumes the scope userdata
    local rec = {
      kind = kind,
      scope = scope,
      progress = not not (opts and opts.progress),
      name = nil,
      seq = {},
      logs = {},
      succeeded = 0,
      failed = nil,
    }
    TASKS[#TASKS + 1] = rec
    function rec.progress(_, d)
      if d.workload then rec.seq[#rec.seq + 1] = "w" .. d.workload end
      if d.processed then rec.seq[#rec.seq + 1] = "p" .. d.processed end
    end
    function rec.log(_, line) rec.logs[#rec.logs + 1] = line end
    function rec.succeed(_) rec.succeeded = rec.succeeded + 1 end
    function rec.fail(_, reason) rec.failed = reason end
    local builder = {}
    function builder.name(_, t)
      rec.name = t
      return builder
    end
    function builder.spawn(_) return rec end
    return builder
  end,
}

-- rt.scope() returns the entry scope; the plugin hands tasks its :child() —
-- a parent-scope cancel SIGKILLs the child via the Lua-state teardown race
-- before the plugin could terminate(). Each :child() is a fresh userdata, and
-- ya.task CONSUMES the scope handed to it (mlua take_userdata): a consumed
-- scope raises on any later use, exactly as the real binding does.
-- cancelled() counts calls so a suite can cancel at a deterministic loop
-- iteration via CANCEL_AT.
local function new_scope(is_child)
  local s = { is_child = is_child }
  function s:cancelled()
    if self.__destructed then error("userdata has been destructed", 0) end
    cancel_calls = cancel_calls + 1
    return CANCEL_AT ~= nil and cancel_calls >= CANCEL_AT
  end
  return s
end
rt = {
  scope = function()
    local s = new_scope(false)
    function s:child() return new_scope(true) end
    return s
  end,
}

fs = {
  cha = function(url)
    local s = tostring(url)
    if io.open(s) then return { is_dir = false } end
    if os.execute("test -d " .. shquote(s)) then return { is_dir = true } end
    return nil
  end,
}

Url = function(s)
  local parent = tostring(s):match("(.*)/[^/]*$") or "."
  return setmetatable({ url = s, parent = parent },
    { __tostring = function(self) return self.url end })
end

cx = { active = { selected = {}, current = { hovered = nil } } }

-- Command stub: mirrors yazi's `Command("sh"):arg({"-c", cmd})` — cmd is a
-- single argv element, so we run `sh -c '<cmd>'`. The plugin always passes
-- --pipe, so squish/unsquish never enter their YAD/Zenity GUI codepath.
local real_popen = io.popen
io.popen = function(cmd)
  if FAKE_POPEN then
    local lines, i = FAKE_POPEN, 0
    return {
      lines = function()
        return function()
          i = i + 1
          return lines[i]
        end
      end,
      close = function() end,
    }
  end
  return real_popen(cmd)
end

Command = setmetatable({}, {
  __call = function(_, name)
    local obj = { argv = { name } }
    function obj.arg(self, a)
      for _, v in ipairs(a) do self.argv[#self.argv + 1] = v end
      return self
    end
    function obj.stdout(self) return self end
    function obj.stderr(self) return self end
    function obj.spawn(self)
      local cmd
      for i, v in ipairs(self.argv) do
        if v == "-c" then cmd = self.argv[i + 1]; break end
      end
      cmd = cmd or table.concat(self.argv, " ")
      if FAKE_CHILD then
        -- A canned child for the live-cancel suite: terminate() records the
        -- call and returns FAKE_TERMINATE (nil -> true); wait() reaps as the
        -- script would after TERM (exit 2).
        local q, qi = FAKE_CHILD, 0
        local function rd()
          qi = qi + 1
          local e = q[qi]; if not e then return nil, 2 end
          return e[1], e[2]
        end
        return {
          read_line = rd,
          read_line_with = rd,
          terminate = function()
            TERMINATED = TERMINATED + 1
            if FAKE_TERMINATE then return FAKE_TERMINATE[1], FAKE_TERMINATE[2] end
            return true
          end,
          wait = function() return { success = false, code = 2 } end,
        }
      end
      if FAKE_STATUS then
        -- A canned exit code, so a suite can assert how one code is reported.
        return {
          read_line = function() return nil, 2 end,
          read_line_with = function() return nil, 2 end,
          wait = function() return { success = FAKE_STATUS == 0, code = FAKE_STATUS } end,
          wait_with_output = function()
            return { status = { success = FAKE_STATUS == 0, code = FAKE_STATUS }, stderr = "", stdout = "" }
          end,
        }
      end
      if DRY then
        RECORDED[#RECORDED + 1] = cmd
        return {
          read_line = function() return nil, 2 end,
          read_line_with = function() return nil, 2 end,
          wait = function() return { success = true } end,
          wait_with_output = function()
            return { status = { success = true }, stderr = "", stdout = "" }
          end,
        }
      end
      local outf, errf, codef = os.tmpname(), os.tmpname(), os.tmpname()
      os.execute(ENV_PREFIX .. "sh -c " .. shquote(cmd)
        .. " > " .. shquote(outf) .. " 2> " .. shquote(errf)
        .. "; printf %d $? > " .. shquote(codef))
      local function rd(f)
        local h = io.open(f); if not h then return "" end
        local c = h:read("*a"); h:close(); os.remove(f); return c
      end
      local out, err, ec = rd(outf), rd(errf), tonumber(rd(codef)) or 1
      local q = {}
      -- yazi's read_line keeps the trailing newline; a matcher that anchors on `$`
      -- has to see the same shape the real plugin sees.
      for l in (out .. "\n"):gmatch("(.-)\n") do q[#q + 1] = { l .. "\n", 0 } end
      for l in (err .. "\n"):gmatch("(.-)\n") do q[#q + 1] = { l .. "\n", 1 } end
      q[#q + 1] = { "", 2 }
      local i = 0
      local function rd()
        i = i + 1
        local e = q[i]; if not e then return nil, 2 end
        return e[1], e[2]
      end
      return {
        read_line = rd,
        read_line_with = rd, -- timeout is irrelevant to the canned queue
        wait = function() return { success = ec == 0, code = ec } end,
        wait_with_output = function()
          return { status = { success = ec == 0 }, stderr = err, stdout = out }
        end,
      }
    end
    return obj
  end,
})
Command.PIPED = "PIPED"

-- ── load plugin ──────────────────────────────────────────────────────────────
local M = dofile(YAZI .. "/main.lua")
-- yazi hands setup(context, opts); opts must land in the second slot, or the
-- plugin keeps its defaults and the suite drives whatever `squish` is on PATH.
M.setup(nil, { squish_cmd = SRC .. "/squish.sh", unsquish_cmd = SRC .. "/unsquish.sh", timeout = 1 })

local function reset()
  NOTIFS, EMITS, RECORDED, LEVELS, TASKS = {}, {}, {}, {}, {}
  TERMINATED, cancel_calls = 0, 0
  cx.active.selected, cx.active.current.hovered = {}, nil
end
local function last_cmd() return RECORDED[#RECORDED] end
local function last_level() return LEVELS[#LEVELS] end
local function notif_has(sub)
  for _, c in ipairs(NOTIFS) do if c:find(sub, 1, true) then return true end end
  return false
end

-- ── build: single source ────────────────────────────────────────────────────
reset()
local d1 = os.tmpname(); os.remove(d1); os.execute("mkdir -p " .. shquote(d1))
local f = io.open(d1 .. "/x.txt", "w"); f:write("hi"); f:close()
cx.active.selected = { d1 }
M.entry(nil, { args = { "build" } })
assert(notif_has("Built"), "build (single) notifies success")
assert(fs.cha(d1 .. ".sqsh") ~= nil, "build (single) created <src>.sqsh")
assert(fs.cha(d1 .. ".sqsh.sha256") ~= nil, "build (single) created checksum")

-- ── build: multiple sources -> archive-YYYYMMDD.sqsh in parent ──────────────
reset()
local parent = os.tmpname(); os.remove(parent); os.execute("mkdir -p " .. shquote(parent))
local a = parent .. "/a"; local b = parent .. "/b"
os.execute("mkdir -p " .. shquote(a) .. " " .. shquote(b))
cx.active.selected = { a, b }
M.entry(nil, { args = { "build" } })
local arch = parent .. "/archive-" .. os.date("%Y%m%d") .. ".sqsh"
assert(fs.cha(arch) ~= nil, "build (multi) created archive-<date>.sqsh")
assert(notif_has("Built"), "build (multi) notifies success")

-- ── build: empty selection ──────────────────────────────────────────────────
reset()
cx.active.selected = {}
M.entry(nil, { args = { "build" } })
assert(notif_has("No item selected"), "build (empty) rejects with NO_SELECTION")

-- ── extract (default dir): uses the multi-build archive whose default
-- extract dir is free; extract-pick (below) covers an explicit path. ──────────
reset()
cx.active.current.hovered = { url = arch, name = "archive.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "extract" } })
assert(notif_has("Extracted successfully"), "extract notifies success")
assert(fs.cha(parent .. "/archive-" .. os.date("%Y%m%d") .. "/a") ~= nil,
  "extract produced expected file in default dir")

-- ── extract-pick: uses ya.input value as target ─────────────────────────────
reset()
os.execute("rm -rf /tmp/extract_pick_dir")
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "extract-pick" } })
local d1name = d1:match("([^/]+)$")
assert(fs.cha("/tmp/extract_pick_dir/" .. d1name .. "/x.txt") ~= nil, "extract-pick used input path")

-- ── mount / unmount: dry, assert generated command ─────────────────────────
DRY = true
reset()
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "mount" } })
assert(last_cmd():match("squish%.sh%s+%-%-pipe%s+%-m%s+'" .. d1 .. "%.sqsh'"), "mount command built as `squish --pipe -m <file>`")
assert(notif_has("Mounted successfully"), "mount notifies success")

reset()
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "unmount" } })
assert(last_cmd():match("squish%.sh%s+%-u%s+'" .. d1 .. "%.sqsh'"), "unmount command built as `squish -u <file>`")
DRY = false

-- ── non-.sqsh hovered for extract -> NEED_SQSH ──────────────────────────────
reset()
cx.active.current.hovered = { url = d1 .. "/x.txt", name = "x.txt", cha = { is_dir = false } }
M.entry(nil, { args = { "extract" } })
assert(notif_has("Select a .sqsh file"), "extract on non-sqsh rejects NEED_SQSH")

-- ── unmount-tracked: parse --list-mounts, build unmount for selection ───────
DRY = true
reset()
FAKE_POPEN = { "/home/u/archive.sqsh -> /tmp/squish-mounts/archive.01.mounted" }
M.entry(nil, { args = { "unmount-tracked" } })
assert(last_cmd():match("squish%.sh%s+%-u%s+'/home/u/archive%.sqsh'"),
  "unmount-tracked parses mounts and builds `squish -u <archive>`")
FAKE_POPEN = nil
DRY = false

-- ── jump: emits tab_create with mountpoint ─────────────────────────────────
reset()
FAKE_POPEN = { "/home/u/archive.sqsh -> /tmp/squish-mounts/archive.01.mounted" }
M.entry(nil, { args = { "jump" } })
assert(EMITS[#EMITS] == "tab_create", "jump emits tab_create")
FAKE_POPEN = nil

-- ── per-phase task gauges ───────────────────────────────────────────────────
-- A fixture emitter stands in for squish/unsquish so the phase lines are exact:
-- hash 10/50/100, then a second phase at 30/100. One task per phase: workload
-- first, then processed deltas (never absolute), and the phase switch succeeds
-- the finished task.
local emitter = os.tmpname()
local ef = io.open(emitter, "w")
ef:write("#!/bin/sh\nprintf 'phase hash\n10\n50\n100\nphase extract\n30\n100\n'\n")
ef:close()
os.execute("chmod +x " .. shquote(emitter))
M.setup(nil, { squish_cmd = emitter, unsquish_cmd = emitter, timeout = 1 })

reset()
local d2 = os.tmpname(); os.remove(d2); os.execute("mkdir -p " .. shquote(d2))
cx.active.selected = { d2 }
M.entry(nil, { args = { "build" } })
assert(#TASKS == 2, "build creates one task per phase")
local t1, t2 = TASKS[1], TASKS[2]
assert(t1.name == "Squish: Hashing:", "each task is named for its phase")
assert(t1.logs[1] == "Hashing:", "each task logs its phase")
assert(t1.seq[1] == "w100", "workload is sent before any processed delta")
assert(t1.seq[2] == "p10" and t1.seq[3] == "p40" and t1.seq[4] == "p50",
  "processed carries deltas, not absolutes")
assert(t1.succeeded == 1, "the phase switch succeeds the finished task")
assert(t2.name == "Squish: Building:", "an unknown phase falls back to the action title")
assert(t1.kind == "custom" and t1.scope and t1.scope.is_child and t1.progress
    and t1.scope ~= t2.scope,
  "tasks are custom, each holds a fresh child scope, and are gauged")
assert(t2.seq[1] == "w100" and t2.seq[2] == "p30" and t2.seq[3] == "p70",
  "the second phase counts from zero")
assert(t2.seq[4] == "p0", "the gauge closes on success")
assert(t1.failed == nil and t2.failed == nil, "no task is ever failed")
assert(t2.succeeded == 1, "EOF succeeds the open task")
assert(notif_has("Built"), "build (emitter) still notifies success")

reset()
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "extract" } })
assert(#TASKS == 2 and TASKS[1].name == "Squish: Hashing:", "extract's verify-hash phase is a task")
assert(TASKS[2].name == "Squish: Extracting:", "extract's phase falls back to its own title")
assert(notif_has("Extracted successfully"), "extract (emitter) still notifies success")

reset()
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "mount" } })
assert(#TASKS == 2 and TASKS[1].name == "Squish: Hashing:", "mount streams its hash phase as a task")
assert(notif_has("Mounted successfully"), "mount (emitter) notifies success")

-- ── a rewinding percentage clamps instead of underflowing ───────────────────
-- processed is a u64 delta in the real API; a negative one would error. The
-- clamp turns a rewind into a held gauge.
local rewind_emitter = os.tmpname()
local rf = io.open(rewind_emitter, "w")
rf:write("#!/bin/sh\nprintf 'phase hash\n50\n30\n100\n'\n")
rf:close()
os.execute("chmod +x " .. shquote(rewind_emitter))
M.setup(nil, { squish_cmd = rewind_emitter, unsquish_cmd = rewind_emitter, timeout = 1 })
reset()
cx.active.selected = { d2 }
M.entry(nil, { args = { "build" } })
assert(TASKS[1].seq[2] == "p50" and TASKS[1].seq[3] == "p0" and TASKS[1].seq[4] == "p70",
  "a rewinding percentage clamps to a zero delta, never negative")
os.execute("rm -f " .. shquote(rewind_emitter))

-- ── silent phases still get a task ──────────────────────────────────────────
-- The hash file is read before the hash in a verify and written after it in a
-- build. Neither step streams percentages, so the task carries the phase and
-- no progress.
local build_emitter = os.tmpname()
local bf = io.open(build_emitter, "w")
bf:write("#!/bin/sh\nprintf 'phase hash\\n10\\n50\\n100\\nphase hashfile-write\\n'\n")
bf:close()
os.execute("chmod +x " .. shquote(build_emitter))
local check_emitter = os.tmpname()
local cf = io.open(check_emitter, "w")
cf:write("#!/bin/sh\nprintf 'phase hashfile-read\\nphase hash\\n10\\n50\\n100\\n'\n")
cf:close()
os.execute("chmod +x " .. shquote(check_emitter))

M.setup(nil, { squish_cmd = build_emitter, unsquish_cmd = build_emitter, timeout = 1 })
reset()
cx.active.selected = { d2 }
M.entry(nil, { args = { "build" } })
assert(#TASKS == 2 and TASKS[2].name == "Squish: Writing hash file...",
  "the hash-file write is its own task")
assert(TASKS[2].seq[1] == "w100" and TASKS[2].seq[2] == "p100",
  "a silent phase's gauge closes on success instead of lingering at 0%")
assert(notif_has("Built"), "build (hash-file emitter) still notifies success")

M.setup(nil, { squish_cmd = check_emitter, unsquish_cmd = check_emitter, timeout = 1 })
reset()
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "verify" } })
assert(#TASKS == 2 and TASKS[1].name == "Squish: Reading hash file...",
  "verify's hash-file read is a task")
assert(#TASKS[1].seq == 1, "a silent phase reports no progress")
assert(TASKS[2].name == "Squish: Hashing:" and TASKS[2].seq[1] == "w100",
  "verify streams hash progress to the gauge")
assert(notif_has("Checksum verified"), "verify (emitter) notifies verified")

-- ── exit code 2 reads as cancelled, not failed ──
-- Code 2 is what unsquish returns when a run is stopped; telling the user
-- "Extraction failed" over a partial directory they just cancelled is a lie.
-- The emitter fixture above overwrote the commands, so name the real ones again.
M.setup(nil, { squish_cmd = SRC .. "/squish.sh", unsquish_cmd = SRC .. "/unsquish.sh", timeout = 1 })
reset()
FAKE_STATUS = 2
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "extract" } })
assert(notif_has("Cancelled"), "a cancelled extraction notifies Cancelled")
assert(notif_has("Extracted successfully") == false, "a cancelled extraction is not a success")
assert(last_level() == "info", "a cancelled extraction is not an error")
FAKE_STATUS = nil

reset()
FAKE_STATUS = 1
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "extract" } })
assert(notif_has("Extraction failed"), "a real failure still reports failure")
assert(last_level() == "error", "a real failure is an error")
FAKE_STATUS = nil

-- ── live cancel: pane C → child-scope cancel → SIGTERM + reap ───────────────
-- The task holds a child scope, so pane `C` cancels it without tearing down
-- the entry (which would SIGKILL the child before the plugin could act). The
-- loop notices via scope:cancelled() and sends SIGTERM, which the script's
-- trap turns into a backend-group kill; wait() reaps the exit-2 run.
reset()
FAKE_CHILD = { { "phase hash\n", 0 }, { "10\n", 0 }, { "50\n", 0 }, { "100\n", 0 } }
CANCEL_AT = 3 -- iterations 1-2 report the phase and 10%; the 3rd cancels
cx.active.selected = { d2 }
M.entry(nil, { args = { "build" } })
assert(TERMINATED == 1, "pane-C cancellation SIGTERMs the child")
assert(#TASKS == 1 and TASKS[1].seq[1] == "w100" and TASKS[1].seq[2] == "p10",
  "phases reported before the cancel survive it")
assert(TASKS[1].succeeded == 0, "a cancelled run does not succeed its open task")
assert(notif_has("Cancelled"), "a live-cancelled run notifies Cancelled")
FAKE_CHILD, CANCEL_AT = nil, nil

-- terminate() on an already-reaped child returns (false, err): tolerate it,
-- still reap, still report.
reset()
FAKE_CHILD = { { "phase hash\n", 0 }, { "10\n", 0 }, { "50\n", 0 }, { "100\n", 0 } }
FAKE_TERMINATE = { false, "already reaped" }
CANCEL_AT = 3
cx.active.selected = { d2 }
M.entry(nil, { args = { "build" } })
assert(TERMINATED == 1 and notif_has("Cancelled"),
  "a failed terminate() is tolerated; the run is still reaped and reported")
FAKE_CHILD, FAKE_TERMINATE, CANCEL_AT = nil, nil, nil

-- ── verify: `squish --check <file>` ───────────────────────────────────────────
-- KDE's context menu has Verify; without this the plugin has no way to check a
-- checksum it did not just write.
DRY = true
reset()
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "verify" } })
assert((last_cmd() or ""):match("squish%.sh%s+%-%-pipe%s+%-%-check%s+" .. shquote(d1 .. ".sqsh")),
  "verify command built as `squish --pipe --check <file>`")
DRY = false

reset()
FAKE_STATUS = 0
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "verify" } })
assert(notif_has("Checksum verified"), "a matching checksum notifies verified")
assert(last_level() == "info", "a verified checksum is not an error")
FAKE_STATUS = nil

reset()
FAKE_STATUS = 1
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "verify" } })
assert(notif_has("Checksum mismatch"), "a failed checksum notifies mismatch")
assert(last_level() == "error", "a failed checksum is an error")
FAKE_STATUS = nil

-- Code 2 from the CLI means the user stopped the verify, not that the archive is corrupt.
reset()
FAKE_STATUS = 2
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "verify" } })
assert(notif_has("Cancelled"), "a cancelled verify notifies Cancelled")
assert(notif_has("Checksum mismatch") == false, "a cancelled verify is not corruption")
assert(last_level() == "info", "a cancelled verify is not an error")
FAKE_STATUS = nil

-- ── unknown action / missing action ───────────────────────────────────────
reset()
M.entry(nil, { args = {} })
assert(notif_has("Usage:"), "missing action shows USAGE")
-- USAGE is the only place a user learns the actions exist; it must name every one.
assert(notif_has("unmount-tracked") and notif_has("jump") and notif_has("verify"),
  "USAGE lists every action the plugin accepts")
reset()
M.entry(nil, { args = { "bogus" } })
assert(notif_has("Unknown action: bogus"), "unknown action reported")

-- ── build-pick: name and level prompts reach the squish command ───────────
DRY = true
reset()
local d3 = os.tmpname(); os.remove(d3); os.execute("mkdir -p " .. shquote(d3))
cx.active.selected = { d3 }
FAKE_INPUTS = { d3 .. ".sqsh", "5" }
M.entry(nil, { args = { "build-pick" } })
assert((last_cmd() or ""):match("%-c 5"), "build-pick passes the typed level as -c")
assert(last_cmd():find(d3 .. ".sqsh", 1, true), "build-pick writes to the typed archive name")
assert((last_cmd() or ""):match("%-%-pipe%s+%-f"), "build passes -f by default: a collision overwrites, not dodges")

-- A non-numeric level is rejected before anything runs.
reset()
cx.active.selected = { d3 }
FAKE_INPUTS = { "", "abc" }
M.entry(nil, { args = { "build-pick" } })
assert(notif_has("Compression level must be a number"), "build-pick rejects a non-numeric level")
assert(#RECORDED == 0, "a rejected level runs nothing")
FAKE_INPUTS = nil
DRY = false
os.execute("rm -rf " .. shquote(d3))


-- ── -f scoping: extract-pick forces overwrite; plain extract keeps the refusal ─
DRY = true
reset()
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
FAKE_INPUTS = { "/tmp/extract_force_dir" }
M.entry(nil, { args = { "extract-pick" } })
assert((last_cmd() or ""):match("unsquish%.sh%s+%-%-pipe%s+%-f"), "extract-pick passes -f (overwrite flow)")
reset()
cx.active.current.hovered = { url = d1 .. ".sqsh", name = "x.sqsh", cha = { is_dir = false } }
M.entry(nil, { args = { "extract" } })
assert(not (last_cmd() or ""):match("%-f"), "plain extract keeps the no-overwrite default")
FAKE_INPUTS = nil
DRY = false


-- Real archives, real extracts and the lock root all live under /tmp; leaving them
-- behind means a suite run dirties the machine and a later run sees an earlier archive.
os.execute("rm -rf " .. shquote(RUNTIME) .. " " .. shquote(d1) .. " " .. shquote(d1 .. ".sqsh") .. " " ..
  shquote(d1 .. ".sqsh.sha256") .. " " .. shquote(parent) .. " " .. shquote(d2) .. " " ..
  shquote(d2 .. ".sqsh") .. " " .. shquote(emitter) .. " " .. shquote(build_emitter) .. " " ..
  shquote(check_emitter) .. " /tmp/extract_pick_dir")

if fails == 0 then
  print("OK: " .. arg[0]:match("[^/]+$"))
else
  print(fails .. " FAILURE(S)")
  os.exit(1)
end
