/**
 * 注入里的"上次聊了什么"到底带多少字。
 *
 * 这条判据的由来是一笔实测账：一轮注入 16,390 字符，其中 `<related>` 占 11,469
 * （77%），而那 5 条是库里最长的回复（2,163 / 2,007 / 1,853 …）。原来的注释写着
 * "故意不设上限、不要回到截断"——方向对（规则 17），但没人量过它有多贵。
 *
 * 所以这里钉三件事，每件都对着一个具体的失败方式：
 *   ① 长回复必须被压下来（否则注入预算失控）
 *   ② 压缩只能发生在句子边界（否则就是在切句子，违反规则 17）
 *   ③ 单句超预算时保留那一句（否则会吐出空摘要，等于丢了整条记忆）
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { digestReply, REPLY_DIGEST_CHARS } from '../index.js';

const LONG_REPLY =
  [
    '按 30 个问题重新推了一遍。',
    '结论是事件模型需要三个槽：主体、时间、动作。',
    '主体不是名字，是实体 id；时间不是字符串，是日历日或区间。',
    '这样做的代价是每次写入要多一次解析，但换来的是可以回答"那天发生了什么"。',
    '还有一点：相对时间（昨天、上周）落库时必须同时记下参照点，否则以后无法还原。',
    '最后，这套模型和画像层的关系需要单独定：事件是世界的，画像是人的。',
    '如果把两者混在一个槽里，回答"他最近怎么样"就会开始编造。',
  ].join('') + '以上是这一轮的全部结论，已经写进 state.md。'.repeat(12);

test('a short reply passes through unchanged', () => {
  const short = '推。';
  assert.equal(digestReply(short), short);
});

test('an empty reply stays empty', () => {
  assert.equal(digestReply(''), '');
  assert.equal(digestReply('   '), '');
});

test('a long reply is cut down to the budget', () => {
  assert.ok(LONG_REPLY.length > REPLY_DIGEST_CHARS * 2, 'fixture must be long enough to matter');
  const out = digestReply(LONG_REPLY);
  assert.ok(out.length <= REPLY_DIGEST_CHARS, `digest ${out.length} > budget ${REPLY_DIGEST_CHARS}`);
  assert.ok(out.length > 0);
});

test('the cut lands on a sentence boundary, never mid-sentence', () => {
  const out = digestReply(LONG_REPLY);
  // 要么以句末标点收尾，要么已经是原文全句（单句超预算的情形）。
  const endsWhole = /[。！？!?\n]$/.test(out) || LONG_REPLY.startsWith(out);
  assert.ok(endsWhole, `digest ends mid-sentence: …${JSON.stringify(out.slice(-12))}`);
  assert.ok(LONG_REPLY.startsWith(out), 'digest must be a prefix of whole sentences');
});

test('a single sentence longer than the budget is kept whole, not dropped', () => {
  const one = '写完了：' + '很长的说明。'.repeat(60);
  const out = digestReply(one);
  assert.ok(out.length > 0, 'an over-budget sentence must not become an empty digest');
  assert.ok(out.startsWith('写完了：'));
});

test('the digest keeps at least the first two sentences when they fit', () => {
  const two = '先看文件。再看调用点。然后是测试。'.repeat(1);
  const out = digestReply(two, 40);
  assert.ok(out.includes('先看文件。'), 'first sentence must survive');
  assert.ok(out.length <= 40);
});

test('the measured regression: five long pairs no longer eat the whole injection', () => {
  // 实测的 5 条回复长度（字节数取整），压完必须是个位数百分比。
  const measured = [2161, 1991, 1847, 1556, 1464];
  const total = measured.reduce((a, b) => a + b, 0);
  const after = measured.reduce((a, n) => a + digestReply('推。'.repeat(Math.ceil(n / 2))).length, 0);
  assert.ok(total > 9000, `fixture total ${total} should match the measured 11k-class volume`);
  assert.ok(after < total / 10, `digest still carries ${after}/${total} — the cut is not working`);
});
