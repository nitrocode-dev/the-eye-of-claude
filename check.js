// node check.js
const assert = require('assert'), { applyEvent, modelName, newerLimit, isAlive, tiredness, isPlanning, working, helpersSay, readWindow, ownerOf, steps } = require('./events.js');
const s = {}, say = (type, content, stop_reason) => applyEvent(s, { type, message: { content, stop_reason } });
assert.deepEqual(say('assistant', [{ type: 'tool_use', id: 'a', name: 'Edit', input: { file_path: '/x/y.js', old_string: 'o', new_string: 'n' } }]), [['cut', 'o'], ['code', 'n']]);
assert.equal(s.say + ' ' + s.detail, 'It is changing y.js');
say('assistant', [{ type: 'tool_use', id: 'b', name: 'mcp__Roblox_Studio__screen_capture', input: {} }]);
assert.equal(s.say, 'It is using Roblox Studio');
say('user', [{ type: 'tool_result', tool_use_id: 'b', content: [{ type: 'image' }] }]);
assert.equal(s.say, 'It is changing');            // the other tool is still running
say('user', [{ type: 'tool_result', tool_use_id: 'a', content: '\x1b[31mok\x1b[0m' }]);
assert.equal(s.mood, 'think');
say('assistant', [{ type: 'text', text: 'done' }], 'end_turn');
assert.equal(s.mood, 'wait');
say('user', 'go'); assert.equal(s.say, 'It heard you');
say('user', [{ type: 'text', text: '[Request interrupted by user]' }]); assert.equal(s.mood, 'wait');
applyEvent(s, { type: 'ai-title', aiTitle: 'T' }); assert.equal(s.title, 'T');
applyEvent(s, { type: 'custom-title', customTitle: 'Mine' }); applyEvent(s, { type: 'ai-title', aiTitle: 'T' }); assert.equal(s.title, 'Mine');
assert.deepEqual(applyEvent(s, { type: 'mode' }), []);
const k = {}; applyEvent(k, { type: 'user', entrypoint: 'claude-desktop' }); assert.equal(k.desktop, true);
applyEvent(k, { type: 'user', entrypoint: 'cli' }); assert.equal(k.desktop, false);   // carried on in a terminal
const h = { helper: true, mood: 'think' };
applyEvent(h, { type: 'finished' }); assert.equal(h.say, 'It has finished');
applyEvent(h, { type: 'assistant', message: { content: [{ type: 'thinking', thinking: '' }] } }); assert.equal(h.mood, 'think');  // resumed
applyEvent(h, { type: 'assistant', message: { content: [{ type: 'text', text: 'x' }], stop_reason: 'end_turn' } }); assert.equal(h.say, 'It has finished');
assert.deepEqual(['claude-opus-5-6', 'claude-haiku-5-5-20261001', 'claude-fable-5', 'claude-sonnet-5-20260101', 'claude-opus-5-6[1m]', 'other'].map(modelName),
  ['Opus 5.6', 'Haiku 5.5', 'Fable 5', 'Sonnet 5', 'Opus 5.6', 'other']);
applyEvent(h, { type: 'assistant', effort: 'high', message: { model: 'claude-opus-5-6', content: [] } }); assert.equal(h.model + h.effort, 'Opus 5.6high');
applyEvent(h, { type: 'assistant', message: { model: '<synthetic>', content: [] } }); assert.equal(h.model, 'Opus 5.6');
const done = { helper: true }, hand = (type, block) => applyEvent(done, { type, message: { content: [block] } });
hand('assistant', { type: 'tool_use', id: 'r', name: 'SubagentHandback', input: {} }); hand('user', { type: 'tool_result', tool_use_id: 'r', content: 'delivered' });
assert.equal(done.say + done.mood, 'It has finishedwait');
hand('user', { type: 'text', text: 'one more thing' }); assert.equal(done.mood, 'think');   // sent back to work
const lim = (used_percentage, resets_at) => ({ used_percentage, resets_at }), now45 = lim(45, 10000);
assert.equal(newerLimit(now45, lim(40, 10000)), now45);              // idle chat repeating an old number
assert.equal(newerLimit(now45, lim(90, 1000)), now45);               // from an earlier window
assert.equal(newerLimit(now45, lim(2, 28000)).used_percentage, 2);   // new window starts over
assert.equal(newerLimit(now45, lim(46, 10000)).used_percentage, 46);
assert.equal(newerLimit(now45, undefined), now45);
const chat = { id: 'a', last: 1e6, mood: 'wait' }, kid = { id: 'a', helper: true, last: 1e6, mood: 'work' }, ids = new Set(['a']), none = new Set();
assert(isAlive(chat, 9e9, ids) && isAlive(kid, 1e6, ids));            // open: stays however long it is quiet
assert(!isAlive(chat, 1e6, none) && !isAlive(kid, 1e6, none));        // closed: gone at once, helpers too
assert(isAlive({ ...kid, mood: 'wait' }, 1e6 + 500, ids) && !isAlive({ ...kid, mood: 'wait' }, 1e6 + 1500, ids));   // finished
const other = { id: 'z', last: 1e6, mood: 'work' };
assert(isAlive(other, 1e6 + 5e4, none) && !isAlive(other, 1e6 + 7e4, none));
assert(isAlive(other, 1e6 + 8e5, null) && !isAlive(other, 1e6 + 1e6, null));
assert(!isAlive({ id: 'a', last: 0 }, 1, ids));
const f = {}, result = (content, is_error) => applyEvent(f, { type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'q', is_error, content }] } });
result('fine'); result("The user doesn't want to proceed with this tool use.", true); assert.equal(f.fails, undefined);
result('Exit code 1', true); assert.equal(f.fails, 1);
assert.deepEqual([lim(70, 10), lim(85, 10), lim(100, 10), lim(100, 1), undefined].map(l => tiredness(l, 5000)), [0, .5, 1, 0, 0]);
const p = {}, mode = m => applyEvent(p, { type: 'permission-mode', permissionMode: m }), tool = (name, is_error) => {
  applyEvent(p, { type: 'assistant', message: { content: [{ type: 'tool_use', id: name, name, input: {} }] } });
  applyEvent(p, { type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: name, is_error, content: '' }] } }); };
mode('plan'); assert.equal(p.plan, true); mode('auto'); assert.equal(p.plan, false);
tool('EnterPlanMode'); assert.equal(p.plan, true);
tool('ExitPlanMode', true); assert.equal(p.plan, true);              // you said no: still planning
tool('ExitPlanMode'); assert.equal(p.plan, false);
const ask = t => { applyEvent(p, { type: 'user', permissionMode: 'auto', message: { content: t } }); mode('auto'); return isPlanning(p); };
assert(ask('Plan: a new shop') && ask('[Request interrupted by user]') && !ask('Start the plan') && !ask('the plan: looks good'));
applyEvent(p, { type: 'assistant', message: { content: [{ type: 'tool_use', id: 'w', name: 'Write', input: { file_path: '/u/.claude/plans/x-drafts/plan-for-review.md' } }] } });
assert(isPlanning(p));
const team = [chat, kid, { ...kid, mood: 'wait' }, { ...kid, id: 'b' }];
assert.equal(working(team, chat, 1e6, ids), 1);                       // not the finished one, not another chat's
assert.deepEqual([[2, 'It has called for help'], [1, 'It is waiting for you'], [2, 'It has a question for you'], [0, 'It is waiting for you']].map(([count, say]) => helpersSay({ count, say })),
  ['2 helpers are working', '1 helper is working', 'It has a question for you', 'It is waiting for you']);
const win = (...more) => [['AXHeading', 'You said: hi'], ['AXStaticText', 'You said: hi'], ['AXStaticText', 'hi there'], ['AXStaticText', '1:43 AM'], ['AXStaticText', '3 subagents working'], ['AXTextArea', ''], ...more];
const cloud = [['AXPopUpButton', 'Environment: Cloud'], ['AXPopUpButton', 'Model: Opus 5.6 High'], ['AXStaticText', 'Permission mode: Plan mode'], ['AXGroup', 'Background tasks'], ['AXButton', 'Stop all'], ['AXButton', 'Horses, View transcript'], ['AXButton', 'play horse_info.gd'], ['AXButton', 'ls'], ['AXButton', 'Show more'], ['AXButton', '244 finished , 10 failed'], ['AXButton', 'horse later']];
assert.deepEqual(readWindow('My game \u2014 Claude', win(...cloud)), { title: 'My game', model: 'Opus 5.6 High', plan: true, count: 3, names: ['Horses'], commands: ['play horse_info.gd'], lines: [['code', 'hi there']] });
assert.equal(readWindow('x', win(['AXPopUpButton', 'Environment: Local'])), null);   // that one has a log
assert.equal(readWindow('Claude', [['AXTextArea', '']]), null);
assert.deepEqual(['x/village_b1', 'river at night', 'ls'].map(c => ownerOf(c, ['Villages and towns', 'Night rides', 'River'])), [0, -1, -1]);
assert.deepEqual(steps('cd /home/a/b; S=/tmp/x; $S/play.sh "$PWD" $S/night_b 4 && ls sounds/*.wav').map(l => l[1]), ['play.sh "$PWD" night_b 4', 'ls sounds/*.wav']);
assert.deepEqual(steps('cd /a'), [['code', 'cd /a']]);
const own = {}, crew = ['Bug hunter', 'River and rescue scene'];
assert.deepEqual(['cd worktrees/agent-a1; ./bugs_nodes', 'cd worktrees/agent-a1; ls', 'extends SceneTree'].map(c => ownerOf(c, crew, own)), [0, 0, -1]);   // unclear: nobody
assert(isAlive({ id: 'a', last: 1, desktop: true }, 3e6, ids) && !isAlive({ id: 'a', last: 1, desktop: true }, 4e6, ids));   // left alone for an hour
assert(isAlive({ screen: true, last: 0 }, 9e9, none));
console.log('ok');
