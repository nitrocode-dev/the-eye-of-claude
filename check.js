// node check.js
const assert = require('assert'), { applyEvent, modelName, newerLimit } = require('./events.js');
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
assert.deepEqual(applyEvent(s, { type: 'mode' }), []);
const h = { helper: true, mood: 'think' };
applyEvent(h, { type: 'finished' }); assert.equal(h.say, 'It has finished');
applyEvent(h, { type: 'assistant', message: { content: [{ type: 'thinking', thinking: '' }] } }); assert.equal(h.mood, 'think');  // resumed
applyEvent(h, { type: 'assistant', message: { content: [{ type: 'text', text: 'x' }], stop_reason: 'end_turn' } }); assert.equal(h.say, 'It has finished');
assert.deepEqual(['claude-opus-5-6', 'claude-haiku-5-5-20261001', 'claude-fable-5', 'claude-sonnet-5-20260101', 'claude-opus-5-6[1m]', 'other'].map(modelName),
  ['Opus 5.6', 'Haiku 5.5', 'Fable 5', 'Sonnet 5', 'Opus 5.6', 'other']);
applyEvent(h, { type: 'assistant', effort: 'high', message: { model: 'claude-opus-5-6', content: [] } }); assert.equal(h.model + h.effort, 'Opus 5.6high');
applyEvent(h, { type: 'assistant', message: { model: '<synthetic>', content: [] } }); assert.equal(h.model, 'Opus 5.6');
const lim = (used_percentage, resets_at) => ({ used_percentage, resets_at }), now45 = lim(45, 10000);
assert.equal(newerLimit(now45, lim(40, 10000)), now45);              // idle chat repeating an old number
assert.equal(newerLimit(now45, lim(90, 1000)), now45);               // from an earlier window
assert.equal(newerLimit(now45, lim(2, 28000)).used_percentage, 2);   // new window starts over
assert.equal(newerLimit(now45, lim(46, 10000)).used_percentage, 46);
assert.equal(newerLimit(now45, undefined), now45);
console.log('ok');
