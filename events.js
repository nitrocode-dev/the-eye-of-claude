// Turns one Claude Code log line into what the window should say and show.
const base = p => String(p || '').split('/').pop();
const lines = (kind, s) => String(s ?? '')
  .replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '').split('\n')
  .map(t => t.replace(/\t/g, '  ').replace(/[\x00-\x1f]/g, '').slice(0, 200))
  .filter(t => t.trim()).slice(0, 300).map(t => [kind, t]);

function describeTool(name, i = {}) {
  switch (name) {
    case 'Bash': return ['It is running a command', i.description || i.command, 'work', lines('code', i.command)];
    case 'Read': return ['It is reading', base(i.file_path), 'read', lines('code', i.file_path)];
    case 'Write': return ['It is writing', base(i.file_path), 'work', lines('code', i.content)];
    case 'Edit': return ['It is changing', base(i.file_path), 'work', [...lines('cut', i.old_string), ...lines('code', i.new_string)]];
    case 'Grep': case 'Glob': case 'ToolSearch':
      return ['It is searching', i.pattern || i.query, 'read', lines('code', i.pattern || i.query)];
    case 'WebSearch': case 'WebFetch': return ['It is out on the web', i.query || i.url, 'read', lines('code', i.query || i.url)];
    case 'Agent': case 'Task': return ['It has called for help', i.description, 'work', lines('code', i.prompt)];
    case 'EnterPlanMode': return ['It is starting a plan', '', 'think', []];
    case 'ExitPlanMode': return ['It has a plan for you', '', 'wait', lines('code', i.plan)];
    case 'AskUserQuestion': return ['It has a question for you', i.questions?.[0]?.question, 'wait', []];
  }
  const [, server, tool] = name.match(/^mcp__(.+?)__(.+)$/) || [, '', name];
  return ['It is using ' + (server ? server.replace(/^claude_ai_/, '').replace(/_/g, ' ') : 'a tool'),
    tool.replace(/_/g, ' '), 'work', lines('code', JSON.stringify(i, null, 2).replace(/\\n/g, '\n'))];
}

// 'claude-opus-5-6' -> 'Opus 5.6'
function modelName(id) {
  const m = id.match(/^claude-([a-z]+)-(\d+)(?:-(\d{1,2}))?(?!\d)/);
  return m ? m[1][0].toUpperCase() + m[1].slice(1) + ' ' + m[2] + (m[3] ? '.' + m[3] : '') : id.replace(/^claude-/, '');
}

// Open chats take turns reporting usage and an idle one repeats an old number, so within one window the highest wins.
function newerLimit(cur, next) {
  if (typeof next?.used_percentage !== 'number' || !next.resets_at) return cur;
  if (!cur || next.resets_at > cur.resets_at + 300) return next;
  return next.resets_at > cur.resets_at - 300 && next.used_percentage > cur.used_percentage ? next : cur;
}

// How worn out the eyes are: 0 up to 70% of the 5 hour limit, 1 at the limit, 0 again once it resets.
function tiredness(limit, now) {
  return limit && limit.resets_at * 1000 > now ? Math.min(Math.max((limit.used_percentage - 70) / 30, 0), 1) : 0;
}

// Should this chat or helper have an eye? `open` holds the ids of open chats, or is null if Claude Code does not say.
function isAlive(s, now, open) {
  if (s.screen) return true;                              // read off the Claude window, which says itself when it is gone
  if (!s.last) return false;
  const quiet = now - s.last, limit = s.helper && s.mood === 'wait' ? 1e3 : 9e5;   // a finished helper goes right away
  if (!open) return quiet < limit;
  if (open.has(s.id)) { s.seen = true; return s.helper ? quiet < limit : !s.desktop || quiet < 36e5; }   // the desktop app keeps a chat open long after you left it
  return !s.seen && quiet < Math.min(limit, 6e4);   // never listed: may be a kind of chat that is not, so go by activity
}

// How many helpers are working for chat `s`.
const working = (all, s, now, open) => all.filter(k => k.helper && k.id === s.id && k.mood !== 'wait' && isAlive(k, now, open)).length;
// What to say about a chat: its helpers, if it is doing nothing itself but waiting for them.
const helpersSay = s => s.count && /^It (is waiting for you|has called for help)$/.test(s.say) ? s.count + (s.count === 1 ? ' helper is working' : ' helpers are working') : s.say || '';

// Is this chat planning? Either in plan mode, or asked with "Plan: ...", which Claude Code does not log as a mode.
const isPlanning = s => !!(s?.plan || s?.asked);

// Updates session state `s` in place and returns the lines to stream.
function applyEvent(s, d) {
  if (d.type === 'ai-title') { if (!s.named) s.title = d.aiTitle; return []; }
  if (d.type === 'custom-title') { s.named = !!d.customTitle; if (s.named) s.title = d.customTitle; return []; }   // a name you gave it wins
  if (d.type === 'finished') { if (s.mood !== 'wait') Object.assign(s, { say: 'It has finished', detail: '', mood: 'wait' }); return []; }
  if (d.permissionMode) s.plan = d.permissionMode === 'plan';
  if (d.entrypoint) s.desktop = d.entrypoint === 'claude-desktop';
  if (d.isMeta || !d.message || (d.type !== 'user' && d.type !== 'assistant')) return [];
  s.pending ||= new Map();
  if (d.type === 'assistant' && d.message.model && d.message.model !== '<synthetic>') {
    s.model = modelName(d.message.model); s.effort = d.perTurnEffort || d.effort || '';
  }
  const set = (say, detail, mood) => Object.assign(s, { say, detail: String(detail || ''), mood, since: Date.parse(d.timestamp) || Date.now() });
  const c = d.message.content, out = [];
  for (const b of typeof c === 'string' ? [{ type: 'text', text: c }] : c || []) {
    if (b.type === 'tool_use') {
      const [say, detail, mood, code] = describeTool(b.name, b.input);
      if (b.name === 'EnterPlanMode' || b.name === 'ExitPlanMode') s.planTool = b;
      if (/[\\/]plans[\\/].*plan-for-review\.md$/.test(b.input?.file_path)) s.asked = true;   // the plan that opens in the sidebar
      if (b.name === 'SubagentHandback') s.handback = b.id;
      s.pending.set(b.id, [say, detail, mood]);
      set(say, detail, mood); out.push(...code);
    } else if (b.type === 'tool_result') {
      s.pending.delete(b.tool_use_id);
      if (!b.is_error && b.tool_use_id === s.planTool?.id) s.plan = s.planTool.name === 'EnterPlanMode';   // it went in or out by itself
      const left = [...s.pending.values()].pop();
      if (b.tool_use_id === s.handback && !b.is_error) set('It has finished', '', 'wait');   // its report is in, a helper's last step
      else left ? set(...left) : set('It is thinking', '', 'think');
      const r = b.content, text = typeof r === 'string' ? r : (r || []).map(x => x.text || '').join('\n');
      if (b.is_error && !text.startsWith("The user doesn't want")) s.fails = (s.fails || 0) + 1;   // you saying no is not a failure
      out.push(...lines('out', text));
    } else if (b.type === 'thinking') {
      set('It is thinking', '', 'think'); out.push(...lines('out', b.thinking));
    } else if (b.type === 'text' && d.type === 'user') {
      s.pending.clear();
      if (b.text.startsWith('[Request interrupted')) set('You stopped it', 'It is waiting for you', 'wait');
      else { s.asked = /^\s*plan:/i.test(b.text); set('It heard you', b.text.slice(0, 160), 'think'); out.push(...lines('code', b.text)); }
    } else if (b.type === 'text') {
      const more = d.message.stop_reason === 'tool_use' || !d.message.stop_reason;
      more ? set('It is speaking', b.text.slice(0, 160), 'think') : set(s.helper ? 'It has finished' : 'It is waiting for you', '', 'wait');
      out.push(...lines('code', b.text));
    }
  }
  return out;
}
// Which helper runs this command? The window does not say, so go by the words of its name. -1 unless one fits best.
// Each helper works in its own folder, so `folders` remembers whose is whose once a name has matched.
function ownerOf(command, names, folders = {}) {
  const folder = command.match(/worktrees\/(agent-\w+)/)?.[1], words = command.toLowerCase().match(/[a-z]+/g) || [];
  const hits = names.map(n => (n.toLowerCase().match(/[a-z]{3,}/g) || []).map(w => w.replace(/s$/, ''))
    .filter(w => !/^(and|the|for|with|from|acros|look|scene|shot|test|play|game)$/.test(w) && words.some(x => x.startsWith(w))).length);
  const best = Math.max(0, ...hits), i = best && hits.filter(h => h === best).length === 1 ? hits.indexOf(best) : -1;
  const known = names.indexOf(folders[folder]);
  if (known >= 0) return known;
  if (folder && i >= 0) folders[folder] = names[i];
  return i;
}
// A command from the window is one long line: give each step its own, without folder paths and set-up.
const steps = c => lines('code', c.replace(/(?:~|\$\w+)?(?:\/[\w.@-]+)*\/([\w.@-]+)/g, '$1').split(/;+\s+|\s+&&\s+|\n/).map(t => t.trim()).filter(t => t && !/^(cd\s|(export\s+)?\w+=\S*$)/.test(t)).join('\n') || c);
// What the Claude app's window shows, as [role, text] pairs, turned into the chat it has open. Null if that chat has its own log, or there is none.
function readWindow(title, items, folders) {
  const starts = /^(You said|Claude responded):/, first = items.findIndex(([role, t]) => role === 'AXHeading' && starts.test(t));
  const find = re => { for (const [, t] of items) { const m = t.match(re); if (m) return m[1]; } };
  if (first < 0 || find(/^Environment: (?!Cloud)(.+)/)) return null;
  const end = items.findIndex(([role], i) => i > first && role === 'AXTextArea'), agents = /^(\d+) (?:sub)?agents? (?:working|running)$/i;
  const text = items.slice(first, end < 0 ? undefined : end).filter(([role, t]) => role === 'AXStaticText' && t.trim().length > 2 && !starts.test(t) && !agents.test(t) && !/^\d+:\d\d( [AP]M)?$/.test(t));
  const count = Math.min(+find(agents) || 0, 999), names = [...new Set(items.map(([, t]) => t.match(/^(.+), View transcript$/)?.[1]).filter(Boolean))].slice(0, count);
  const from = items.findIndex(([role, t]) => role === 'AXGroup' && t === 'Background tasks'), commands = [];
  if (from >= 0) for (const [role, t] of items.slice(from + 1)) {
    if (role === 'AXGroup' || /^\d+ finished/.test(t)) break;
    if (role !== 'AXButton' || /^(Background tasks|Reorder .*|Stop (all|this task)|Show (more|less)|.*, View transcript)$/.test(t)) continue;
    const i = ownerOf(t, names, folders); if (i >= 0) commands[i] = t;   // the newest one wins
  }
  return { title: title.replace(/ [—-] Claude$/, ''), model: find(/^Model: (.+)/) || '', plan: /plan/i.test(find(/^Permission mode: (.+)/) || ''), count, names, commands, lines: text.flatMap(([, t]) => lines('code', t)) };
}
if (typeof module !== 'undefined') module.exports = { applyEvent, modelName, newerLimit, isAlive, tiredness, isPlanning, working, helpersSay, readWindow, ownerOf, steps };
