import assert from 'node:assert/strict';
import test from 'node:test';

import {HttpsError} from 'firebase-functions/v2/https';

import {
  createDeleteUserDataHandler,
  extractAuthenticatedUid,
} from '../src/account/delete_user_data.ts';

test('extractAuthenticatedUid rejects missing, blank, or slash-containing uids', () => {
  for (const request of [
    {auth: undefined, data: undefined},
    {auth: null, data: {}},
    {auth: {uid: ''}, data: {}},
    {auth: {uid: '   '}, data: {}},
    {auth: {uid: 'bad/uid'}, data: {}},
  ]) {
    assert.throws(
      () => extractAuthenticatedUid(request),
      (error: unknown) =>
        error instanceof HttpsError && error.code === 'unauthenticated',
    );
  }
});

test('extractAuthenticatedUid rejects caller-supplied parameters to enforce auth.uid-only deletion', () => {
  for (const data of [
    {uid: 'other-user'},
    {userId: 'other-user'},
    {force: true},
    'other-user',
    ['other-user'],
    123,
  ]) {
    assert.throws(
      () => extractAuthenticatedUid({auth: {uid: 'caller-uid'}, data}),
      (error: unknown) =>
        error instanceof HttpsError && error.code === 'invalid-argument',
    );
  }
});

test('createDeleteUserDataHandler deletes only the authenticated caller uid and returns deleted status', async () => {
  const deletedUids: string[] = [];
  const infoLogs: Array<{message: string; context: Record<string, unknown>}> = [];

  const handler = createDeleteUserDataHandler({
    deleteUserFirestoreData: async (uid) => {
      deletedUids.push(uid);
      return {
        anonymizedOrderCount: 1,
        anonymizedMerchantOrderCount: 1,
        cleanedIdempotencyCount: 1,
      };
    },
    logInfo: (message, context) => {
      infoLogs.push({message, context});
    },
  });

  const first = await handler({auth: {uid: 'user-a'}, data: undefined});
  const second = await handler({auth: {uid: 'user-b'}, data: {}});

  assert.deepEqual(first, {status: 'deleted'});
  assert.deepEqual(second, {status: 'deleted'});
  assert.deepEqual(deletedUids, ['user-a', 'user-b']);
  assert.equal(infoLogs.length, 2);
  assert.equal(infoLogs[0]?.context.uid, 'user-a');
});

test('createDeleteUserDataHandler wraps unexpected storage failures into internal HttpsError', async () => {
  const errorLogs: Array<{message: string; context: Record<string, unknown>}> = [];

  const handler = createDeleteUserDataHandler({
    deleteUserFirestoreData: async () => {
      throw new Error('secret internal connection string');
    },
    logError: (message, context) => {
      errorLogs.push({message, context});
    },
  });

  await assert.rejects(
    () => handler({auth: {uid: 'user-a'}, data: null}),
    (error: unknown) =>
      error instanceof HttpsError &&
      error.code === 'internal' &&
      !error.message.includes('secret internal connection string'),
  );
  assert.equal(errorLogs.length, 1);
  assert.equal(errorLogs[0]?.context.uid, 'user-a');
});
