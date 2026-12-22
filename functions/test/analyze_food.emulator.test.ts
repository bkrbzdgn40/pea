import assert from 'node:assert/strict';
import test from 'node:test';

test(
  'food analysis quota stops at the daily limit and resets the next day',
  {skip: process.env.FIRESTORE_EMULATOR_HOST === undefined},
  async () => {
    const {deleteApp, initializeApp} = await import('firebase-admin/app');
    const {getFirestore} = await import('firebase-admin/firestore');
    const {DAILY_FOOD_ANALYSIS_LIMIT, reserveFoodAnalysisQuota} = await import(
      '../src/food/analyze_food.ts'
    );

    const projectId = process.env.GCLOUD_PROJECT ?? 'demo-pea';
    const app = initializeApp({projectId}, `food-quota-${Date.now()}`);
    const firestore = getFirestore(app);
    const uid = `food-quota-${Date.now()}`;
    const today = new Date('2026-12-22T12:00:00Z');
    const nextLocalDay = new Date('2026-12-22T21:30:00Z');

    try {
      for (let index = 0; index < DAILY_FOOD_ANALYSIS_LIMIT; index += 1) {
        assert.equal(await reserveFoodAnalysisQuota(firestore, uid, today), true);
      }
      assert.equal(await reserveFoodAnalysisQuota(firestore, uid, today), false);
      assert.equal(
        await reserveFoodAnalysisQuota(firestore, uid, nextLocalDay),
        true,
      );
    } finally {
      await firestore.recursiveDelete(firestore.collection('users').doc(uid));
      await deleteApp(app);
    }
  },
);
