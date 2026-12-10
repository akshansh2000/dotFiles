#!/usr/bin/env python3
# over9k-local/apply.py - this machine's changes to Over9k (github.com/herunan/herdr-over9k),
# re-applied after every copy of its mods (update.sh runs this; safe to run again).
#
#   python3 -I apply.py [--check]      (--check: report only, change nothing)
#
# Over9k's files are upstream's and get replaced on each update, so nothing here
# edits them by hand: each patch is an exact find/replace. A patch whose new text
# is already there is skipped; one whose old text isn't there exactly once FAILS
# and is left out (that piece behaves as upstream's until its anchor is fixed
# here), and the exit status is 1 so update.sh can say so.
#
# Why each exists:
#   colours      MARK (project names, to-do circles) and LINK_COLORS used fixed
#                hex; they now read the theme's own colours, so they follow
#                theme/colors.sh -> themes/catppuccin-mocha.json.
#   claude-dirs  Over9k only knew ~/.claude. claudek runs Claude Code with
#                CLAUDE_CONFIG_DIR=~/.claude-krypton, so every ~/.claude-*/ is
#                read too, and a Krypton session resumes through claudek.
#   rules        the to-do and hand-off rules go to every Claude config dir's
#                CLAUDE.md and nowhere else (Codex/Pi/Kimi aren't used here, and
#                handoff.sh would otherwise create ~/.codex again), and never
#                replace a symlink with a copy (upstream rewrites with mv).
#   accounts     the status line and Usage cover every Claude config dir: limits
#                saved per account, and a Usage row for each other account (shown
#                even when the main account is billed by use). An account counts
#                as billed by use only on evidence (a cloud setting, a Bedrock
#                model, ANTHROPIC_API_KEY), not "no limits but a cost", which an
#                idle subscription session also reports.
#   stale        a Usage limit last read before it reset shows "–" and when it
#                was read, not 0% (sessions elsewhere, e.g. on the Mac mini,
#                save no reading here).
#   sidebar      everything (spaces, computers, sub-agents) starts expanded at
#                every start, "Parked" starts folded, and only a double-click
#                folds or opens a row (renaming is in the pane menu).
#   update       Help & options' Update runs update.sh instead of install.sh
#                (install.sh would merge keys into "global"; ours are per layout).
#   keys         Over9k's keys live under "layout:over9k", so the main layout
#                keeps ctrl-tab = tab.next and plain tab/pane close.
#   conductor    a "conductor" chip on an agent row whose terminal is a harness
#                conductor (labels harness.role=conductor, harness.conductor=<name>),
#                in that conductor's theme colour (the cockpit, ~/Code/harness).
import json, os, sys

HOME = os.path.expanduser("~")
APP = os.environ.get("HERDR_APP_HOME") or os.path.join(HOME, ".config", "herdr-app")
MODS = os.path.join(APP, "mods")
CHECK = "--check" in sys.argv[1:]

MARK_OLD = 'const MARK = { ansi6: "#22a99a", ansi3: "#e3814f", ansi4: "#5b8def", ansi5: "#8b7cf6", ansi2: "#3fae6a", ansi1: "#d9649a" };'
MARK_NEW = '''// over9k-local: the theme's own colours (theme/colors.sh), looked up when drawn.
const MARK = {};
for (const k of ["ansi6", "ansi3", "ansi4", "ansi5", "ansi2", "ansi1"]) Object.defineProperty(MARK, k, { enumerable: true, get: () => theme()[k] });'''

RULE_LOOP_OLD = 'for f in "$HOME/.claude/CLAUDE.md" "$HOME/.codex/AGENTS.md" "$HOME/.pi/agent/AGENTS.md" "${KIMI_CODE_HOME:-$HOME/.kimi-code}/AGENTS.md"; do'
RULE_LOOP_NEW = 'for f in "$HOME/.claude/CLAUDE.md" "$HOME"/.claude-*/CLAUDE.md; do  # over9k-local: every Claude config dir, nothing else'
SYMLINK_GUARD = '[ -L "$f" ] && continue  # over9k-local: mv would replace the link with a copy'

# (name, file under mods/, old, new)
PATCHES = [
    ("colours: sidebar MARK", "over9k/main.js", MARK_OLD, MARK_NEW),
    ("colours: to-do MARK", "over9k-todos/main.js", MARK_OLD, MARK_NEW),
    ("colours: LINK_COLORS", "over9k/main.js",
     '''const LINK_COLORS = ["#5b8def", "#e3814f", "#3fae6a", "#d9649a", "#8b7cf6", "#22a99a",
  "#d4a72c", "#e05a5a", "#3ba7d9", "#8cb83a", "#c26bd6", "#b08a5a"];''',
     '''// over9k-local: the theme's colours (theme/colors.sh), not fixed hex.
const LINK_COLORS = () => ["accent", "ansi4", "ansi3", "ansi2", "ansi1", "ansi5", "ansi6"].map((k) => theme()[k]);'''),
    ("colours: LINK_COLORS use", "over9k/main.js",
     "this.linkColors[address] = LINK_COLORS.reduce(",
     "this.linkColors[address] = LINK_COLORS().reduce("),

    ("claude-dirs: CONFIGS", "over9k/claude-info.py",
     'OUT = os.path.join(HOME, ".cache", "over9k", "agents")\n',
     'OUT = os.path.join(HOME, ".cache", "over9k", "agents")\n'
     '# over9k-local: every Claude config dir: ~/.claude and ~/.claude-<name> (claudek\'s CLAUDE_CONFIG_DIR).\n'
     'CONFIGS = [os.path.join(HOME, ".claude")] + sorted(d for d in glob.glob(os.path.join(HOME, ".claude-*")) if os.path.isdir(os.path.join(d, "sessions")))\n'),
    ("claude-dirs: transcript_of", "over9k/claude-info.py",
     '''def transcript_of(session, cwd):
    if not session:
        return None
    if cwd:
        p = os.path.join(HOME, ".claude", "projects", re.sub(r"[^A-Za-z0-9]", "-", cwd), f"{session}.jsonl")
        if os.path.isfile(p):
            return p
    found = glob.glob(os.path.join(HOME, ".claude", "projects", "*", f"{session}.jsonl"))
    if found:
        return found[0]
    # A new conversation (just after /clear) has no file until its first message:
    # its path still says which one it is.
    return os.path.join(HOME, ".claude", "projects", re.sub(r"[^A-Za-z0-9]", "-", cwd), f"{session}.jsonl") if cwd else None''',
     '''def transcript_of(session, cwd, base=os.path.join(HOME, ".claude")):  # over9k-local: base = its config dir
    if not session:
        return None
    if cwd:
        p = os.path.join(base, "projects", re.sub(r"[^A-Za-z0-9]", "-", cwd), f"{session}.jsonl")
        if os.path.isfile(p):
            return p
    found = glob.glob(os.path.join(base, "projects", "*", f"{session}.jsonl"))
    if found:
        return found[0]
    # A new conversation (just after /clear) has no file until its first message:
    # its path still says which one it is.
    return os.path.join(base, "projects", re.sub(r"[^A-Za-z0-9]", "-", cwd), f"{session}.jsonl") if cwd else None'''),
    ("claude-dirs: sessions scan", "over9k/claude-info.py",
     '    for f in glob.glob(os.path.join(HOME, ".claude", "sessions", "*.json")):',
     '    for base, f in ((b, f) for b in CONFIGS for f in glob.glob(os.path.join(b, "sessions", "*.json"))):  # over9k-local'),
    ("claude-dirs: transcript base", "over9k/claude-info.py",
     '        path = transcript_of(s.get("sessionId"), s.get("cwd"))',
     '        path = transcript_of(s.get("sessionId"), s.get("cwd"), base)'),
    ("claude-dirs: stale-file check", "over9k/claude-info.py",
     'mine = "/.claude/projects/" in (json.load(open(dest)).get("transcript") or "").replace(os.sep, "/")',
     'mine = re.search(r"/\\.claude[^/]*/projects/", (json.load(open(dest)).get("transcript") or "").replace(os.sep, "/")) is not None  # over9k-local'),
    ("claude-dirs: resume list", "over9k-new-menu/main.js",
     '''  claude: `if [ -n "$1" ]; then set -- "$HOME/.claude/projects/$(printf %s "$1" | sed 's/[^a-zA-Z0-9]/-/g')"/*.jsonl
else set -- "$HOME"/.claude/projects/*/*.jsonl; fi''',
     '''  claude: `if [ -n "$1" ]; then s=$(printf %s "$1" | sed 's/[^a-zA-Z0-9]/-/g'); set -- "$HOME/.claude/projects/$s"/*.jsonl "$HOME"/.claude-*/projects/"$s"/*.jsonl
else set -- "$HOME"/.claude/projects/*/*.jsonl "$HOME"/.claude-*/projects/*/*.jsonl; fi'''),
    ("claude-dirs: resume account", "over9k-new-menu/resume.sh",
     '''    [ -n "$id" ] && exec claude --resume "$id"
''',
     '''    # over9k-local: a session kept in another Claude config dir resumes on that
    # account: Krypton's through claudek (a fish function on the laptop, a zsh one
    # on the Mac mini), any other with CLAUDE_CONFIG_DIR.
    if [ -n "$id" ]; then
      for d in "$HOME"/.claude-*/; do
        ls "$d"projects/*/"$id".jsonl >/dev/null 2>&1 || continue
        if [ "$d" = "$HOME/.claude-krypton/" ]; then
          command -v fish >/dev/null 2>&1 && fish -c 'functions -q claudek' 2>/dev/null && exec fish -c 'claudek $argv' -- --resume "$id"
          command -v zsh >/dev/null 2>&1 && zsh -ic 'whence -w claudek' 2>/dev/null | grep -q ': function' && exec zsh -ic 'claudek "$@"' zsh --resume "$id"
        fi
        export CLAUDE_CONFIG_DIR="${d%/}"
      done
    fi
    [ -n "$id" ] && exec claude --resume "$id"
'''),
    ("claude-dirs: + menu folders", "over9k-new-menu/main.js",
     '  for d in "$HOME"/.claude/projects/*/; do',
     '  for d in "$HOME"/.claude/projects/*/ "$HOME"/.claude-*/projects/*/; do  # over9k-local'),
    ("claude-dirs: options folders", "over9k-options/main.js",
     '  for d in "$HOME"/.claude/projects/*/; do',
     '  for d in "$HOME"/.claude/projects/*/ "$HOME"/.claude-*/projects/*/; do  # over9k-local'),
    ("claude-dirs: to-do hook", "over9k-todos/todo-hook.sh",
     '''grep -q '<!-- over9k:todo -->' "$HOME/.claude/CLAUDE.md" 2>/dev/null || exit 0''',
     '''grep -q '<!-- over9k:todo -->' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/CLAUDE.md" 2>/dev/null || exit 0  # over9k-local'''),
    ("claude-dirs: to-do hook in every settings.json", "over9k-options/setup.sh",
     '''    command -v jq >/dev/null 2>&1 && hook "$on" UserPromptSubmit over9k-todos/todo-hook.sh "sh \\"$mods/over9k-todos/todo-hook.sh\\""''',
     '''    # over9k-local: in every Claude config dir's settings.json
    command -v jq >/dev/null 2>&1 && for c in "$HOME/.claude" "$HOME"/.claude-*/; do
      [ -d "$c" ] || continue; settings="${c%/}/settings.json"
      hook "$on" UserPromptSubmit over9k-todos/todo-hook.sh "sh \\"$mods/over9k-todos/todo-hook.sh\\""
    done'''),

    ("accounts: status line in every settings.json", "over9k-options/setup.sh",
     '''    was="$HOME/.claude/.over9k-statusline-was.json"
    ours='test("over9k[^/\\"]*/claude-statusline\\\\.sh")'
''',
     '''    # over9k-local: in every Claude config dir (each saves its own limits: claude-statusline.sh)
    for c in "$HOME/.claude" "$HOME"/.claude-*/; do
    [ -d "$c" ] || continue; c=${c%/}; settings="$c/settings.json"
    was="$c/.over9k-statusline-was.json"
    ours='test("over9k[^/\\"]*/claude-statusline\\\\.sh")'
'''),
    ("accounts: status line loop end", "over9k-options/setup.sh",
     '''      edit "if ((.statusLine.command // \\"\\") | $ours) then del(.statusLine) else . end"
    fi
    exit 0 ;;''',
     '''      edit "if ((.statusLine.command // \\"\\") | $ours) then del(.statusLine) else . end"
    fi
    done  # over9k-local
    exit 0 ;;'''),
    ("accounts: limits file per config dir", "over9k/claude-statusline.sh",
     'u="$HOME/.cache/over9k/usage"; mkdir -p "$u"',
     '''u="$HOME/.cache/over9k/usage"
# over9k-local: another Claude config dir (claudek's ~/.claude-krypton) keeps its
# limits apart, in usage/<its name without the dot>/claude.json (over9k-usage reads them).
case "${CLAUDE_CONFIG_DIR:-}" in ""|"$HOME/.claude"|"$HOME/.claude/") ;; *) n=${CLAUDE_CONFIG_DIR%/}; n=${n##*/}; u="$u/${n#.}" ;; esac
mkdir -p "$u"'''),
    ("accounts: API only on evidence", "over9k/claude-statusline.sh",
     """[ -n "$api" ] || ! printf '%s' "$in" | jq -e '.rate_limits == null and (.cost.total_cost_usd // 0) > 0' >/dev/null 2>&1 || api=API\n""",
     """# over9k-local: billed by use only with an API key: a subscription session idle long
# enough also has no rate_limits but some cost, and upstream's guess from that saved
# "API" over the account's real limits (the Mac's idle sessions did, 2026-12-07).
[ -n "$api" ] || [ -z "${ANTHROPIC_API_KEY:-}" ] || api=API\n"""),
    ("accounts: Usage reads every account", "over9k-usage/main.js",
     '    this.mine = { claude, api, plan, account, codex, agy };',
     '''    // over9k-local: each other Claude config dir (claudek's ~/.claude-krypton): its limits
    // (usage/claude-<name>/claude.json, from claude-statusline.sh), plan and account (<dir>/.claude.json).
    const others = [];
    const dirs = (await exec("sh", ["-c", 'for d in "$HOME"/.claude-*/; do [ -d "$d" ] && basename "$d"; done']).catch(() => null))?.stdout ?? "";
    for (const d of dirs.split("\\n").filter(Boolean)) {
      const limits = await readJson(`${dir}/${d.replace(/^\\./, "")}/claude.json`);
      const [p, acc] = ((await exec("sh", ["-c", `jq -r '.oauthAccount.planDisplayName // "", .oauthAccount.accountUuid // ""' "$HOME/$1/.claude.json" 2>/dev/null`, "sh", d]).catch(() => null))?.stdout ?? "").split("\\n").map((x) => x.trim());
      others.push({ name: d.replace(/^\\.claude-/, ""), claude: limits, plan: p, account: acc || null });
    }
    this.mine = { claude, api, plan, account, codex, agy, others };'''),
    ("accounts: Usage row per account", "over9k-usage/main.js",
     '''      ].filter(Boolean) });
    }
    if (codex) {
''',
     '''      ].filter(Boolean) });
    }
    // over9k-local: a row for each other account, after this one (Options' Claude switch covers them too),
    // from this computer's reading and connected computers' of the same account: the newest wins.
    // Outside the branch above, so they show even when this account is billed by use.
    for (const o of this.mine.others ?? []) {
      const sub = (x) => !x.api && !x.bedrock && (x.five_hour || x.seven_day);
      const readings = [o.claude, ...Object.values(this.remote).flatMap((r) => r.others ?? [])
        .filter((x) => x.name === o.name && (!o.account || !x.account || x.account === o.account)).map((x) => x.claude)].filter((x) => x && sub(x));
      if (!readings.length) continue;
      const f = readings.map((x) => x.five_hour).reduce(further, null), w = readings.map((x) => x.seven_day).reduce(further, null);
      const at = Math.max(0, ...readings.map((x) => x.at ?? 0)) || null;
      out.push({ key: `claude-${o.name}`, service: "claude", name: `Claude · ${o.name[0].toUpperCase()}${o.name.slice(1)}`, plan: planName(o.plan), limits: [
        f && limit("5h", f.used_percentage, f.resets_at, at), w && limit("7d", w.used_percentage, w.resets_at, at)].filter(Boolean) });
    }
    if (codex) {
'''),
    # Other machines' readings of the other accounts too (Krypton on the Mac mini), one JSON
    # line each after the account line (which is always printed now, so the lines keep their places).
    ("accounts: other machines' accounts", "over9k-usage/main.js",
     'echo; ${ACCOUNT}`;\n',
     '''echo; echo "$(${ACCOUNT})"; for d in "$HOME"/.claude-*/; do k=$(basename "$d" | cut -c2-); [ -s "$u/$k/claude.json" ] && jq -c --arg k "$k" --slurpfile l "$u/$k/claude.json" '{name: ($k | ltrimstr("claude-")), account: (.oauthAccount.accountUuid // null), claude: $l[0]}' "$d.claude.json" 2>/dev/null; done`;
// over9k-local: REMOTE's last part prints, per other Claude config dir there, {name, account, claude}.
'''),
    ("accounts: keep other machines' accounts", "over9k-usage/main.js",
     '          this.remote[m] = { claude: claude && { ...claude, account: account?.trim() || null }, agy: json(g) };\n',
     '''          this.remote[m] = { claude: claude && { ...claude, account: account?.trim() || null }, agy: json(g),
            // over9k-local: its other accounts' readings (REMOTE's lines after the account).
            others: (r?.stdout ?? "").split("\\n").filter((l) => l.startsWith('{"name":')).map(json).filter(Boolean) };
'''),

    # A limit read before its last reset: "–" and when it was read, not a confident 0%.
    ("stale: helpers", "over9k-usage/main.js",
     'const dayName = (day) => { const [, m, d] = day.split("-"); return `${MONTHS[m - 1]} ${Number(d)}`; };\n',
     r'''const dayName = (day) => { const [, m, d] = day.split("-"); return `${MONTHS[m - 1]} ${Number(d)}`; };
// over9k-local: a limit last read before it reset shows "–", not 0%: what's been used
// since is unknown until a session on this computer replies again (and saves a reading).
const pct = (l) => (l.stale ? "–" : `${Math.round(l.used)}%`);
const readAt = (s) => { const d = new Date(s * 1000), p = (n) => String(n).padStart(2, "0"); return `${MONTHS[d.getMonth()]} ${d.getDate()}, ${p(d.getHours())}:${p(d.getMinutes())}`; };
const staleTip = (l) => `Reset since the last reading${l.read ? ` (${readAt(l.read)})` : ""}; the next reply in a session here updates it`;
'''),
    ("stale: limit marks it", "over9k-usage/main.js",
     '    const limit = (label, used, resetsAt) => resetsAt && resetsAt <= now ? { label, used: 0, left: null } :',
     '    // over9k-local: `read` (when the reading was saved) and `stale` once it has reset since.\n'
     '    const limit = (label, used, resetsAt, read) => resetsAt && resetsAt <= now ? { label, used: 0, left: null, stale: true, read } :'),
    ("stale: main row's reading time", "over9k-usage/main.js",
     '      const five = seen.map((x) => x.five_hour).reduce(further, null), seven = seen.map((x) => x.seven_day).reduce(further, null);\n'
     '      if (five || seven) out.push({ key: "claude", name: "Claude", plan: planName(plan), limits: [\n'
     '        five && limit("5h", five.used_percentage, five.resets_at),\n'
     '        seven && limit("7d", seven.used_percentage, seven.resets_at),\n',
     '      const five = seen.map((x) => x.five_hour).reduce(further, null), seven = seen.map((x) => x.seven_day).reduce(further, null);\n'
     '      const read = Math.max(0, ...seen.map((x) => x.at ?? 0)) || null; // over9k-local: the newest reading\n'
     '      if (five || seven) out.push({ key: "claude", name: "Claude", plan: planName(plan), limits: [\n'
     '        five && limit("5h", five.used_percentage, five.resets_at, read),\n'
     '        seven && limit("7d", seven.used_percentage, seven.resets_at, read),\n'),
    ("stale: strip tooltip", "over9k-usage/main.js",
     r'''(s.limits ?? []).map((l) => `${l.label}: ${Math.round(l.used)}%${l.left != null ? `, resets in ${left(l.left)}` : ""}`).join("\n");''',
     r'''(s.limits ?? []).map((l) => `${l.label}: ${pct(l)}${l.stale ? `, ${staleTip(l)}` : ""}${l.left != null ? `, resets in ${left(l.left)}` : ""}`).join("\n");'''),
    ("stale: strip number", "over9k-usage/main.js",
     '(el) => el.child(div().text_color(this.color(t, top.used)).child(`${Math.round(top.used)}%`))',
     '(el) => el.child(div().text_color(top.stale ? t.dim : this.color(t, top.used)).child(pct(top)))'),
    ("stale: row number", "over9k-usage/main.js",
     '.child(div().w(32).flex_none().flex().justify_end().text_color(this.color(t, top.used)).child(`${Math.round(top.used)}%`)))',
     '.child(div().id(`pct-${s.key}`).w(32).flex_none().flex().justify_end().text_color(top.stale ? t.dim : this.color(t, top.used))\n'
     '                .when(Boolean(top.stale), (d) => d.tooltip(staleTip(top))).child(pct(top))))'),
    ("stale: limit list number", "over9k-usage/main.js",
     '.child(div().w(30).flex_none().flex().justify_end().text_color(this.color(t, l.used)).child(`${Math.round(l.used)}%`))',
     '.child(div().w(30).flex_none().flex().justify_end().text_color(l.stale ? t.dim : this.color(t, l.used)).child(pct(l)))'),

    # The sidebar: everything expanded at every start, and a fold only on a double-click.
    ("sidebar: expanded at start", "over9k/main.js",
     '    this.folded = new Set(JSON.parse(localStorage.getItem("machines.folded") ?? "[]"));\n',
     '    // over9k-local: every start opens with everything expanded (folds last until then).\n'
     '    for (const k of ["machines.folded", "agents.folded", "agents.subsOpen", "projects.closedOpen", "projects.closedOpenOn"]) localStorage.removeItem(k);\n'
     '    this.folded = new Set(JSON.parse(localStorage.getItem("machines.folded") ?? "[]"));\n'),
    ("sidebar: sub-agents shown", "over9k/main.js",
     '    try { this.subsOpen = new Set(JSON.parse(localStorage.getItem("agents.subsOpen") ?? "[]")); } catch { this.subsOpen = new Set(); }\n',
     '''    // over9k-local: sub-agents show unless folded (upstream: hidden until opened). Still
    // "subsOpen", so the code using it is untouched: has() = shown, add() shows, delete() folds.
    const subsFolded = new Set();
    this.subsOpen = { has: (k) => !subsFolded.has(k), add: (k) => subsFolded.delete(k), delete: (k) => subsFolded.add(k), *[Symbol.iterator]() {} };
'''),
    ("sidebar: count chip double-click", "over9k/main.js",
     '        cx.stop_propagation();\n        this.subsOpen.has(a.address) ? this.subsOpen.delete(a.address) : this.subsOpen.add(a.address);\n',
     '        cx.stop_propagation();\n        if (_e.click_count !== 2) return; // over9k-local: folds on a double-click only\n'
     '        this.subsOpen.has(a.address) ? this.subsOpen.delete(a.address) : this.subsOpen.add(a.address);\n'),
    ("sidebar: agent row double-click", "over9k/main.js",
     '          if (e.click_count === 2) return this.renamePane(p, a, tab);\n          this.sel.clear();\n          this.anchor = `p:${p.pane}`;\n'
     '          // An agent with things under it: a click shows or hides them too (as its chip does).\n          if (a && this.subCount(a) > 0) {\n',
     '          this.sel.clear();\n          this.anchor = `p:${p.pane}`;\n'
     '          // over9k-local: a double-click shows or hides what\'s under it (rename: the pane menu).\n'
     '          if (a && this.subCount(a) > 0 && e.click_count === 2) {\n'),
    ("sidebar: folder row double-click", "over9k/main.js",
     '          this.anchor = key;\n          folded ? this.agentsFolded.delete(key) : this.agentsFolded.add(key);\n',
     '          this.anchor = key;\n          if (e.click_count === 2) folded ? this.agentsFolded.delete(key) : this.agentsFolded.add(key); // over9k-local\n'),
    ("sidebar: worktree row double-click", "over9k/main.js",
     '            this.anchor = key;\n            this.agentsFolded.has(key) ? this.agentsFolded.delete(key) : this.agentsFolded.add(key);\n',
     '            this.anchor = key;\n            if (e.click_count === 2) this.agentsFolded.has(key) ? this.agentsFolded.delete(key) : this.agentsFolded.add(key); // over9k-local\n'),
    ("sidebar: computer heading double-click", "over9k/main.js",
     '        .on_click((_e, cx) => {\n          folded ? this.folded.delete(m) : this.folded.add(m);\n',
     '        .on_click((_e, cx) => {\n          if (_e.click_count !== 2) return; // over9k-local: folds on a double-click only\n'
     '          folded ? this.folded.delete(m) : this.folded.add(m);\n'),
    ("sidebar: Parked double-click", "over9k/main.js",
     '      .on_click((_e, cx) => {\n        if (m) {\n          this.closedOpenOn[m] = !open;\n',
     '      .on_click((_e, cx) => {\n        if (_e.click_count !== 2) return; // over9k-local: opens/folds on a double-click only\n'
     '        if (m) {\n          this.closedOpenOn[m] = !open;\n'),
    ("sidebar: space row passes the click", "over9k/main.js",
     '        else if (from === i) { this.sel.clear(); this.anchor = `s:${w.id}`; this.clickSpace(w); }\n',
     '        else if (from === i) { this.sel.clear(); this.anchor = `s:${w.id}`; this.clickSpace(w, _e); }\n'),
    ("sidebar: space row double-click", "over9k/main.js",
     '  clickSpace(w) {\n    const folded = this.agentsFolded.has(w.id);\n    if (!w.active) {\n      run("space.select", { id: w.id });\n'
     '      if (!folded) return;\n      this.agentsFolded.delete(w.id);\n    } else if (!this.hasTerms(w.id)) return;\n',
     '  clickSpace(w, e) {\n    const folded = this.agentsFolded.has(w.id);\n    if (!w.active) {\n      run("space.select", { id: w.id });\n'
     '      if (!folded) return;\n      this.agentsFolded.delete(w.id);\n'
     '    } else if (!this.hasTerms(w.id) || e?.click_count !== 2) return; // over9k-local: folds on a double-click only\n'),

    ("rules: to-do rule files", "over9k-todos/todo.sh",
     '  ' + RULE_LOOP_OLD + '\n    [ -d "$(dirname "$f")" ] || continue\n',
     '  ' + RULE_LOOP_NEW + '\n    [ -d "$(dirname "$f")" ] || continue\n    ' + SYMLINK_GUARD + '\n'),
    ("rules: hand-off rule files", "over9k/handoff.sh",
     '    ' + RULE_LOOP_OLD + '\n      [ "${2:-}" = on ] && mkdir -p "$(dirname "$f")"\n      [ -d "$(dirname "$f")" ] || continue\n',
     '    ' + RULE_LOOP_NEW + '\n      [ -d "$(dirname "$f")" ] || continue\n      ' + SYMLINK_GUARD + '\n'),

    ("update: Update runs update.sh", "over9k-options/main.js",
     '  git pull -q --no-rebase --ff-only origin "$2" && sh ./install.sh --yes --no-claude --home "$3"',
     '  sh "$3/over9k-local/update.sh"  # over9k-local: instead of git pull + install.sh'),

    # The harness cockpit's conductor chip (~/Code/harness/herdr-app/over9k-patch.py).
    ("conductor: chip", "over9k/main.js",
     '''  endChips(a, p, t) {
    const to = this.sshedTo(p.terminal, "self");
    const els = [
''',
     '''  endChips(a, p, t) {
    const to = this.sshedTo(p.terminal, "self");
    // over9k-local: a harness conductor (labels harness.role=conductor and
    // harness.conductor=<name>, ~/Code/harness) gets a "conductor" chip in its colour.
    const labels = (this.frame.terms ?? []).find((k) => k.address === p.terminal)?.labels;
    const conductor = labels?.["harness.role"] === "conductor" ? labels["harness.conductor"] : null;
    const cc = conductor && (theme()[{ krypton: "ansi3", personal: "ansi5", career: "ansi6" }[conductor]] ?? t.accent);
    const els = [
      conductor && div().flex_none().px(5).rounded(4).border_1().border_color(cc).text_color(cc).text_size(10.5).child("conductor"),
'''),
]

# Over9k's keys (its over9k/keys.json), scoped to its layout.
KEYS = {
    "layout:over9k": {
        "ctrl-tab": "over9k.switcher",
        "ctrl-shift-w": "over9k.close-tab",
        "ctrl-shift-x": "over9k.close-pane",
    },
    "mod:over9k-switcher": {
        "ctrl-tab": "over9k-switcher.next",
        "ctrl-shift-tab": "over9k-switcher.prev",
    },
}
# macOS: Cmd for the close keys, as upstream's keys.macos.json has them.
if sys.platform == "darwin":
    KEYS["layout:over9k"] = {"ctrl-tab": "over9k.switcher", "cmd-shift-w": "over9k.close-tab", "cmd-shift-x": "over9k.close-pane"}


def patch_files():
    texts, changed, failed = {}, set(), []
    for name, rel, old, new in PATCHES:
        path = os.path.join(MODS, rel)
        if path not in texts:
            try:
                texts[path] = open(path, encoding="utf-8").read()
            except OSError as e:
                print(f"FAILED   {name}: {e}")
                failed.append(name)
                continue
        text = texts[path]
        if new in text:
            print(f"ok       {name}")
        elif text.count(old) == 1:
            texts[path] = text.replace(old, new)
            changed.add(path)
            print(f"applied  {name}")
        else:
            print(f"FAILED   {name}: its old text is in {rel} {text.count(old)} times, not once")
            failed.append(name)
    for path in changed if not CHECK else ():
        tmp = path + ".over9k-local.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(texts[path])
        os.chmod(tmp, os.stat(path).st_mode)
        os.replace(tmp, path)
    return failed


def merge_keys():
    path = os.path.join(APP, "keys.json")
    keys = json.load(open(path, encoding="utf-8"))
    added = []
    for section, binds in KEYS.items():
        have = keys.setdefault(section, {})
        for key, action in binds.items():
            if key not in have:  # one you set yourself stays yours
                have[key] = action
                added.append(f"{section} {key}")
    if added and not CHECK:
        tmp = path + ".over9k-local.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(keys, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.replace(tmp, path)
    print(f"keys     {'added ' + ', '.join(added) if added else 'ok'}")


failed = patch_files()
merge_keys()
if failed:
    print(f"\n{len(failed)} patch(es) failed; those parts run as upstream's until apply.py is fixed.")
sys.exit(1 if failed else 0)
