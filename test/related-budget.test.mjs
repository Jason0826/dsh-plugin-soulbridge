/**
 * `<related>` 的体积上限：这是一条不变式，不是一个记账数字。
 *
 * 由来（2026-12-07 实测 518 次注入）：这个块占注入体积的 88–97%，p95 35,825 字符、
 * 单轮最大 99,650；其中一条 43,637 字符的用户原文被连续注回了两轮。原因是
 * `rowToTurnPair` 返回用户侧全文，而渲染只对助手侧过 digestReply。
 *
 * 这里判的不是"现在平均多少"（那是快照，样本一变就失效，上一版行数棘轮涨了
 * 3,247 行、豁免 58 次），而是"渲染器有没有守住它自己声明的上限"——
 * 输入再大也必须被拒收，所以这组判据永远不用跟着数据改。
 *
 * 四条断言各对一种失败方式：
 *   ① 超长轮次必须整轮不注（不是切半句，规则 17）
 *   ② 注不进去的条数必须写出来（规则 18）
 *   ③ 注入正文不得超过预算（块每轮常驻，不能无限长）
 *   ④ 没有超限时不得出现省略说明（不许无端声称丢了东西）
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { selectRelatedBody } from '../index.js';

const pair = (id, userText, assistantText = '好的。') => ({ id, userText, assistantText });
const REPEAT = (n) => '这是一段很长的用户原文。'.repeat(n);

test('related: 超过单轮上限的轮次整轮不注，且不做半句截断', () => {
  const long = REPEAT(200); // 200 × 11 = 2,200 字符，远超 700
  const { lines, pickedIds } = selectRelatedBody([pair('tp_short', '短问题'), pair('tp_long', long)]);
  assert.deepEqual(pickedIds, ['tp_short']);
  assert.equal(lines.length, 2); // 一条 [Q]/[A] + 一条省略说明
  assert.ok(!lines.join('\n').includes('这是一段很长的用户原文'), '超长轮次的原文一个字都不该出现');
});

test('related: 注不进去的条数要写进块里', () => {
  const long = REPEAT(200);
  const { lines, skipped } = selectRelatedBody([pair('tp_long', long), pair('tp_long2', long), pair('tp_ok', '短问题')]);
  assert.equal(skipped, 2);
  assert.ok(
    lines.some((line) => line.includes('另有 2 轮因过长未注')),
    `省略说明缺失，实际：${JSON.stringify(lines)}`,
  );
});

test('related: 正文不超过预算，且至少保留一轮', () => {
  const pairs = Array.from({ length: 5 }, (_, i) => pair(`tp_${i}`, REPEAT(40) + i)); // 每轮 400+ 字符
  const { lines, chars } = selectRelatedBody(pairs);
  assert.ok(lines.length >= 1, '一轮都不留等于这个块白算了');
  assert.ok(chars <= 2500, `正文 ${chars} 字符超过预算 2500`);
});

test('related: 全部超限时仍要说明，不是安静地变成空块', () => {
  const long = REPEAT(200);
  const { lines, pickedIds } = selectRelatedBody([pair('tp_a', long), pair('tp_b', long)]);
  assert.deepEqual(pickedIds, []);
  assert.equal(lines.length, 1);
  assert.ok(lines[0].includes('另有 2 轮因过长未注'));
});

test('related: 没有超限时不声称丢东西', () => {
  const { lines, skipped } = selectRelatedBody([pair('tp_1', '第一个问题'), pair('tp_2', '第二个问题')]);
  assert.equal(skipped, 0);
  assert.ok(!lines.some((line) => line.includes('未注')));
});

test('related: 整个块远小于改动前的量级（回退保护）', () => {
  // 改动前实测 p95 35,825 字符。这里用一个"全是最长合法轮次"的极端输入，
  // 断言输出仍在一个数量级以下。
  const pairs = Array.from({ length: 5 }, (_, i) => pair(`tp_${i}`, REPEAT(60) + i)); // 660 字符，刚好在上限内
  const { chars } = selectRelatedBody(pairs);
  assert.ok(chars < 4000, `极端输入下仍应为 ${chars} 字符（预算 2500 + 块标签开销）`);
});
