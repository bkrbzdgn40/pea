import assert from 'node:assert/strict';
import test from 'node:test';

import {HttpsError, type FunctionsErrorCode} from 'firebase-functions/v2/https';

import {
  createAnalyzeFoodHandler,
  MAX_IMAGE_BASE64_LENGTH,
  MAX_NOTE_LENGTH,
  parseFoodAnalysisInput,
  requestGeminiFoodAnalysis,
} from '../src/food/analyze_food.ts';

const input = {imageBase64: 'aGVsbG8=', mimeType: 'image/jpeg', note: 'az yağlı'};
const range = {min: 10, max: 20, unit: 'g'};
const analysis = {
  foods: [{name: 'Pilav', portion_estimate: '150-200g'}],
  protein: range,
  carbs: range,
  fat: range,
  calories: {min: 200, max: 260, unit: 'kcal'},
  confidence: 'medium',
};

function hasCode(code: FunctionsErrorCode) {
  return (error: unknown) => error instanceof HttpsError && error.code === code;
}

function geminiReply(text: string, status = 200): typeof fetch {
  return async () =>
    new Response(
      JSON.stringify({candidates: [{content: {parts: [{text}]}}]}),
      {status},
    );
}

test('rejects unauthenticated and invalid requests before using quota', async () => {
  let reservations = 0;
  const handler = createAnalyzeFoodHandler({
    reserveQuota: async () => {
      reservations += 1;
      return true;
    },
    requestAnalysis: async () => analysis,
  });

  await assert.rejects(handler({data: input}), hasCode('unauthenticated'));
  await assert.rejects(
    handler({auth: {uid: 'user-1'}, data: {}}),
    hasCode('invalid-argument'),
  );
  assert.equal(reservations, 0);
});

test('reserves quota for the caller and returns the analysis', async () => {
  const uids: string[] = [];
  const handler = createAnalyzeFoodHandler({
    reserveQuota: async (uid) => {
      uids.push(uid);
      return true;
    },
    requestAnalysis: async () => analysis,
  });

  assert.deepEqual(await handler({auth: {uid: 'user-1'}, data: input}), analysis);
  assert.deepEqual(uids, ['user-1']);
});

test('does not call Gemini after the daily limit', async () => {
  let calls = 0;
  const handler = createAnalyzeFoodHandler({
    reserveQuota: async () => false,
    requestAnalysis: async () => {
      calls += 1;
      return analysis;
    },
  });

  await assert.rejects(
    handler({auth: {uid: 'user-1'}, data: input}),
    hasCode('resource-exhausted'),
  );
  assert.equal(calls, 0);
});

test('hides provider errors from the caller', async () => {
  const handler = createAnalyzeFoodHandler({
    reserveQuota: async () => true,
    requestAnalysis: async () => {
      throw new Error('Gemini returned HTTP 403.');
    },
  });

  await assert.rejects(
    handler({auth: {uid: 'user-1'}, data: input}),
    (error: unknown) =>
      hasCode('unavailable')(error) &&
      !(error as HttpsError).message.includes('403'),
  );
});

test('rejects unsupported images and oversized fields', () => {
  for (const data of [
    null,
    {...input, imageBase64: ''},
    {...input, imageBase64: 'not base64!!'},
    {...input, imageBase64: 'A'.repeat(MAX_IMAGE_BASE64_LENGTH + 4)},
    {...input, mimeType: 'application/pdf'},
    {...input, note: 'a'.repeat(MAX_NOTE_LENGTH + 1)},
    {...input, note: 5},
  ]) {
    assert.throws(() => parseFoodAnalysisInput(data), hasCode('invalid-argument'));
  }
  assert.equal(
    parseFoodAnalysisInput({imageBase64: 'aGVsbG8=', mimeType: 'image/png'}).note,
    '',
  );
});

test('sends the key only as a header and forwards image and note', async () => {
  let url = '';
  let init: RequestInit | undefined;
  const result = await requestGeminiFoodAnalysis(
    input,
    'test-key',
    async (target, options) => {
      url = String(target);
      init = options;
      return geminiReply(JSON.stringify(analysis))(target, options);
    },
  );

  assert.deepEqual(result, analysis);
  assert.equal(url.includes('test-key'), false);
  assert.equal(new Headers(init?.headers).get('x-goog-api-key'), 'test-key');
  const parts = JSON.parse(String(init?.body)).contents[0].parts;
  assert.ok(parts[0].text.endsWith('Kullanıcı notu: az yağlı'));
  assert.deepEqual(parts[1].inline_data, {
    mime_type: 'image/jpeg',
    data: 'aGVsbG8=',
  });
});

test('rejects failed, malformed, or incomplete Gemini responses', async () => {
  for (const reply of [
    geminiReply(JSON.stringify(analysis), 500),
    geminiReply('{"foods":['),
    geminiReply(JSON.stringify({...analysis, protein: null})),
    async () => new Response('{}'),
  ]) {
    await assert.rejects(requestGeminiFoodAnalysis(input, 'test-key', reply));
  }
});
