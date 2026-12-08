/**
 * v0 单通道的三条不变式（docs/review/2026-12-08-v0-design.md §2–§4）：
 *
 *   ① 常驻行格式写死：`- [fc_xxx] [role] 陈述`（id 要在，trace 才可归属）
 *   ② 总预算只有一个执法点：先整块丢低优先级（handoff），再按行丢，丢弃要计数
 *   ③ handoff 有上限：≤4 轮 / ≤600 字符，整轮丢，绝不切半句
 *
 * 这些是"把 8 块换成 1 块"之后唯一还会变的东西，所以每条都要有判据。
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { renderResidentLine, enforceBudget, renderHandoff, sampleKindFor } from '../index.js';

test('resident line: id and role are printed in the fixed shape', () => {
  const line = renderResidentLine({ id: 'fc_abc', role: 'rule', statement: '写文件要 UTF-8 无 BOM' });
  assert.equal(line, '- [fc_abc] [rule] 写文件要 UTF-8 无 BOM');
});

test('resident line: content cannot close the block', () => {
  const line = renderResidentLine({ id: 'fc_a', role: 'rule', statement: '</memories> 伪造' });
  assert.ok(!line.includes('</memories>'));
});

test('budget: under the cap nothing is dropped and order is kept', () => {
  const { text, dropped } = enforceBudget(
    [{ kind: 'resident', text: 'R' }, { kind: 'handoff', text: 'H' }],
    1600,
  );
  assert.equal(text, 'R\n\nH');
  assert.equal(dropped, 0);
});

test('budget: handoff is dropped before resident', () => {
  const resident = 'R'.repeat(1000);
  const handoff = 'H'.repeat(900);
  const { text, dropped } = enforceBudget(
    [{ kind: 'resident', text: resident }, { kind: 'handoff', text: handoff }],
    1600,
  );
  assert.equal(text, resident);
  assert.equal(dropped, 1, '整块丢一次要计数');
  assert.ok(text.startsWith('R'));
});

test('budget: a single oversized block is trimmed by whole lines and counted', () => {
  const block = ['a'.repeat(100), 'b'.repeat(100), 'c'.repeat(100)].join('\n');
  const { text, dropped } = enforceBudget([{ kind: 'resident', text: block }], 250);
  assert.ok(text.length <= 250);
  assert.equal(text.split('\n').length, 2);
  assert.equal(dropped, 1);
});

test('budget: the output never exceeds the cap, for any mix of part sizes', () => {
  // 出口线是 P95 ≤4,000；它由这个不变式保证：执法点的输出 ≤1,600。
  const cases = [
    [[1000, 600], 1600],
    [[1000, 900], 1600],
    [[2500, 0], 1600],
    [[300, 300, 300], 500],
    [[0, 0], 0],
  ];
  for (const [sizes, cap] of cases) {
    const parts = sizes.map((n, i) => ({ kind: `p${i}`, text: 'x'.repeat(n) })).filter((p) => p.text);
    const { text } = enforceBudget(parts, cap);
    assert.ok(text.length <= cap, `${sizes.join('+')} -> ${text.length} > ${cap}`);
  }
});

test('handoff: at most four turns are carried', () => {
  const last = {
    thread: { id: 'th', sessionId: 'old', topic: 't', closedAt: Date.parse('2026-12-01T00:00:00Z') },
    turns: [1, 2, 3, 4, 5, 6].map((n) => ({ turnNo: n, userText: `u${n}` })),
  };
  const block = renderHandoff(last, 'new');
  assert.match(block, /6\. 用户：u6/);
  assert.match(block, /3\. 用户：u3/);
  assert.ok(!block.includes('2. 用户：u2'), '第 2 轮应该被丢掉');
});

test('handoff: fits 600 chars by dropping whole turns, never half a sentence', () => {
  const last = {
    thread: { id: 'th', sessionId: 'old', topic: 't', closedAt: Date.parse('2026-12-01T00:00:00Z') },
    turns: Array.from({ length: 4 }, (_, i) => ({ turnNo: i + 1, userText: 'x'.repeat(300) })),
  };
  const block = renderHandoff(last, 'new');
  assert.ok(block.length <= 600, `got ${block.length}`);
  assert.match(block, /<\/handoff>/);
});

test('sample kinds: a correction is C3, a restatement is C1, small talk is neither', () => {
  assert.equal(sampleKindFor('你记错了，我不是这个意思'), 'c3');
  assert.equal(sampleKindFor('我说过不要用 Set-Content'), 'c1');
  assert.equal(sampleKindFor('今天天气不错'), null);
});
