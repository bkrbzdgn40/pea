import assert from 'node:assert/strict';
import test from 'node:test';

const firestoreEmulatorHost = process.env.FIRESTORE_EMULATOR_HOST;
const authEmulatorHost = process.env.FIREBASE_AUTH_EMULATOR_HOST;

test(
  'deleteUserData recursively deletes users/{uid} subcollections and anonymizes payment records',
  {skip: firestoreEmulatorHost === undefined},
  async () => {
    const {deleteApp, initializeApp} = await import('firebase-admin/app');
    const {getFirestore, Timestamp} = await import('firebase-admin/firestore');
    const {
      createDeleteUserDataHandler,
      deleteUserFirestoreData,
      ANONYMIZED_ORDERS_COLLECTION,
    } = await import('../src/account/delete_user_data.ts');
    const {reserveFoodAnalysisQuota} = await import(
      '../src/food/analyze_food.ts'
    );
    const {FirestorePaymentSessionRepository} = await import(
      '../src/payments/paytr/payment_session_repository.ts'
    );
    const {FirestorePaytrCallbackRepository} = await import(
      '../src/payments/paytr/paytr_callback_repository.ts'
    );
    const {parsePaytrCallbackInput} = await import(
      '../src/payments/paytr/paytr_callback_contract.ts'
    );

    const projectId = process.env.GCLOUD_PROJECT ?? 'demo-pea';
    const app = initializeApp({projectId}, `delete-user-data-${Date.now()}`);
    const firestore = getFirestore(app);
    const sessionRepo = new FirestorePaymentSessionRepository(firestore);
    const callbackRepo = new FirestorePaytrCallbackRepository(firestore);

    const suffix = `${Date.now()}`;
    const targetUid = `delete-target-${suffix}`;
    const otherUid = `delete-other-${suffix}`;
    const targetPii = {
      email: 'target-buyer@example.com',
      fullName: 'Target Secret Buyer',
      phone: '05559876543',
      address: 'Target Secret Street No 42',
    };

    const paidHash = `${suffix}p`.padEnd(64, 'a').slice(0, 64);
    const activeHash = `${suffix}r`.padEnd(64, 'b').slice(0, 64);
    const otherHash = `${suffix}o`.padEnd(64, 'c').slice(0, 64);
    const paidMerchantOid = `PEADLTPAID${suffix}`;
    const activeMerchantOid = `PEADLTACT${suffix}`;
    const otherMerchantOid = `PEADLTOTH${suffix}`;

    let paidOrderId = '';
    let paidAttemptId = '';
    let activeOrderId = '';
    let activeAttemptId = '';
    let otherOrderId = '';

    try {
      const targetRef = firestore.collection('users').doc(targetUid);
      const now = Timestamp.fromMillis(1_700_000_000_000);
      await targetRef.set({
        createdAt: now,
        locale: 'tr',
      });
      await targetRef.collection('goals').doc('weeklySessions').set({
        id: 'weeklySessions',
        ownerId: targetUid,
        type: 'weeklySessions',
        period: 'weekly',
        targetValue: 3,
        status: 'active',
        createdAt: now,
        updatedAt: now,
      });
      await targetRef
        .collection('progressContributions')
        .doc('session_1')
        .set({
          id: 'session_1',
          ownerId: targetUid,
          challengeId: 'push_up_volume',
          value: 12,
        });
      await targetRef.collection('activityDays').doc('2026-08-07').set({
        id: '2026-08-07',
        ownerId: targetUid,
        trustedSessionCount: 1,
      });
      assert.equal(await reserveFoodAnalysisQuota(firestore, targetUid), true);
      assert.equal(
        (await targetRef.collection('foodAnalysisUsage').get()).size,
        1,
      );
      await targetRef.collection('achievementEvents').doc('guide-step:1').set({
        id: 'guide-step:1',
        ownerId: targetUid,
        type: 'guideStepOpened',
      });
      await targetRef
        .collection('rewards')
        .doc('medal:push_up_volume:daily:2026-08-07')
        .set({
          id: 'medal:push_up_volume:daily:2026-08-07',
          ownerId: targetUid,
          kind: 'challengeMedal',
        });
      await targetRef
        .collection('rewards')
        .doc('achievement:first_reliable_analysis')
        .set({
          id: 'achievement:first_reliable_analysis',
          ownerId: targetUid,
          kind: 'achievement',
        });
      await targetRef.collection('sessions').doc('session_1').set({
        id: 'session_1',
        ownerId: targetUid,
        exerciseType: 'squat',
      });
      await targetRef
        .collection('sessions')
        .doc('session_1')
        .collection('reps')
        .doc('rep_0001')
        .set({
          id: 'rep_0001',
          ownerId: targetUid,
          sessionId: 'session_1',
          repIndex: 1,
        });

      const paidReserved = await sessionRepo.reserve({
        userId: targetUid,
        contractVersion: 1,
        idempotencyHash: paidHash,
        requestFingerprint: 'd'.repeat(64),
        customer: targetPii,
        cart: {
          currencyCode: 'TRY',
          subtotalMinor: 79900,
          lines: [
            {
              productId: 'phone_tripod',
              productName: 'Telefon Tripodu',
              quantity: 1,
              unitPriceMinor: 79900,
              lineTotalMinor: 79900,
            },
          ],
        },
        merchantOid: paidMerchantOid,
        nowMilliseconds: 1_700_000_000_000,
      });
      assert.equal(paidReserved.kind, 'reserved');
      if (paidReserved.kind !== 'reserved') {
        throw new Error('Expected paid reservation.');
      }
      paidOrderId = paidReserved.orderId;
      paidAttemptId = paidReserved.attemptId;

      await sessionRepo.markReady({
        userId: targetUid,
        orderId: paidOrderId,
        attemptId: paidAttemptId,
        idempotencyHash: paidHash,
        merchantOid: paidMerchantOid,
        iframeToken: 'paid-iframe-token',
        iframeUrl: 'https://www.paytr.com/odeme/guvenli/paid-iframe-token',
      });
      const paidCallback = parsePaytrCallbackInput({
        merchant_oid: paidMerchantOid,
        status: 'success',
        total_amount: '79900',
        hash: `${'A'.repeat(43)}=`,
        payment_type: 'card',
        currency: 'TL',
        payment_amount: '79900',
        test_mode: '1',
      });
      assert.equal((await callbackRepo.apply({callback: paidCallback})).kind, 'applied');

      const activeReserved = await sessionRepo.reserve({
        userId: targetUid,
        contractVersion: 1,
        idempotencyHash: activeHash,
        requestFingerprint: 'e'.repeat(64),
        customer: targetPii,
        cart: {
          currencyCode: 'TRY',
          subtotalMinor: 49900,
          lines: [
            {
              productId: 'resistance_band',
              productName: 'Direnc Bandi',
              quantity: 1,
              unitPriceMinor: 49900,
              lineTotalMinor: 49900,
            },
          ],
        },
        merchantOid: activeMerchantOid,
        nowMilliseconds: 1_700_000_100_000,
      });
      assert.equal(activeReserved.kind, 'reserved');
      if (activeReserved.kind !== 'reserved') {
        throw new Error('Expected active reservation.');
      }
      activeOrderId = activeReserved.orderId;
      activeAttemptId = activeReserved.attemptId;
      await sessionRepo.markReady({
        userId: targetUid,
        orderId: activeOrderId,
        attemptId: activeAttemptId,
        idempotencyHash: activeHash,
        merchantOid: activeMerchantOid,
        iframeToken: 'active-iframe-token',
        iframeUrl: 'https://www.paytr.com/odeme/guvenli/active-iframe-token',
      });

      const otherRef = firestore.collection('users').doc(otherUid);
      await otherRef.set({createdAt: now});
      await otherRef.collection('sessions').doc('session_other').set({
        id: 'session_other',
        ownerId: otherUid,
      });
      const otherReserved = await sessionRepo.reserve({
        userId: otherUid,
        contractVersion: 1,
        idempotencyHash: otherHash,
        requestFingerprint: 'f'.repeat(64),
        customer: {
          email: 'other@example.com',
          fullName: 'Other User',
          phone: '05550000001',
          address: 'Other Street 1',
        },
        cart: {
          currencyCode: 'TRY',
          subtotalMinor: 79900,
          lines: [
            {
              productId: 'phone_tripod',
              productName: 'Telefon Tripodu',
              quantity: 1,
              unitPriceMinor: 79900,
              lineTotalMinor: 79900,
            },
          ],
        },
        merchantOid: otherMerchantOid,
        nowMilliseconds: 1_700_000_200_000,
      });
      assert.equal(otherReserved.kind, 'reserved');
      if (otherReserved.kind !== 'reserved') {
        throw new Error('Expected other reservation.');
      }
      otherOrderId = otherReserved.orderId;

      const handler = createDeleteUserDataHandler({
        deleteUserFirestoreData: (uid) => deleteUserFirestoreData(firestore, uid),
      });
      const response = await handler({
        auth: {uid: targetUid},
        data: {},
      });
      assert.deepEqual(response, {status: 'deleted'});

      const targetDoc = await targetRef.get();
      assert.equal(targetDoc.exists, false);
      assert.equal((await targetRef.listCollections()).length, 0);

      for (const collectionPath of [
        'goals',
        'progressContributions',
        'activityDays',
        'foodAnalysisUsage',
        'achievementEvents',
        'rewards',
        'sessions',
        'orders',
      ]) {
        const snapshot = await targetRef.collection(collectionPath).get();
        assert.equal(
          snapshot.size,
          0,
          `Expected 0 docs in users/${targetUid}/${collectionPath}`,
        );
      }
      assert.equal(
        (await targetRef.collection('sessions').doc('session_1').collection('reps').get()).size,
        0,
      );
      assert.equal(
        (await targetRef.collection('orders').doc(paidOrderId).collection('paymentAttempts').get()).size,
        0,
      );
      assert.equal(
        (await targetRef.collection('orders').doc(paidOrderId).collection('paymentEvents').get()).size,
        0,
      );

      for (const orderId of [paidOrderId, activeOrderId]) {
        const anonOrder = await firestore
          .collection(ANONYMIZED_ORDERS_COLLECTION)
          .doc(orderId)
          .get();
        assert.equal(anonOrder.exists, true);
        const data = anonOrder.data();
        assert.equal(data?.ownerId, undefined);
        assert.equal(data?.uid, undefined);
        assert.equal(data?.customer, undefined);
        assert.equal(data?.requestFingerprint, undefined);
        assert.ok(data?.anonymizedAt !== undefined);
        const serialized = JSON.stringify(data);
        assert.equal(serialized.includes(targetUid), false);
        assert.equal(serialized.includes(targetPii.email), false);
        assert.equal(serialized.includes(targetPii.fullName), false);
        assert.equal(serialized.includes(targetPii.phone), false);
        assert.equal(serialized.includes(targetPii.address), false);
      }

      const paidAnonRef = firestore
        .collection(ANONYMIZED_ORDERS_COLLECTION)
        .doc(paidOrderId);
      assert.equal((await paidAnonRef.get()).data()?.idempotencyHash, undefined);
      const paidAttempts = await paidAnonRef
        .collection('paymentAttempts')
        .doc(paidAttemptId)
        .get();
      assert.equal(paidAttempts.exists, true);
      assert.equal(paidAttempts.data()?.iframeToken, undefined);
      assert.equal(paidAttempts.data()?.iframeUrl, undefined);
      assert.equal(
        (await paidAnonRef.collection('paymentEvents').doc(paidCallback.eventId).get()).exists,
        true,
      );

      const paidMerchant = await firestore
        .collection('_paytrMerchantOrders')
        .doc(paidMerchantOid)
        .get();
      assert.equal(paidMerchant.exists, true);
      assert.equal(paidMerchant.data()?.ownerId, undefined);
      assert.equal(
        paidMerchant.data()?.orderPath,
        `${ANONYMIZED_ORDERS_COLLECTION}/${paidOrderId}`,
      );
      assert.equal(
        JSON.stringify(paidMerchant.data()).includes(targetUid),
        false,
      );

      const activeMerchant = await firestore
        .collection('_paytrMerchantOrders')
        .doc(activeMerchantOid)
        .get();
      assert.equal(activeMerchant.exists, true);
      assert.equal(activeMerchant.data()?.ownerId, undefined);
      assert.equal(
        activeMerchant.data()?.orderPath,
        `${ANONYMIZED_ORDERS_COLLECTION}/${activeOrderId}`,
      );
      assert.equal(
        activeMerchant.data()?.attemptPath,
        `${ANONYMIZED_ORDERS_COLLECTION}/${activeOrderId}/paymentAttempts/${activeAttemptId}`,
      );

      const paidIdempotency = await firestore
        .collection('_paymentSessionIdempotency')
        .doc(paidHash)
        .get();
      assert.equal(paidIdempotency.exists, false);

      const activeIdempotency = await firestore
        .collection('_paymentSessionIdempotency')
        .doc(activeHash)
        .get();
      assert.equal(activeIdempotency.exists, true);
      assert.equal(activeIdempotency.data()?.ownerId, undefined);
      assert.equal(activeIdempotency.data()?.requestFingerprint, undefined);
      assert.equal(
        activeIdempotency.data()?.orderPath,
        `${ANONYMIZED_ORDERS_COLLECTION}/${activeOrderId}`,
      );
      assert.equal(
        JSON.stringify(activeIdempotency.data()).includes(targetUid),
        false,
      );

      const lateCallback = parsePaytrCallbackInput({
        merchant_oid: activeMerchantOid,
        status: 'success',
        total_amount: '49900',
        hash: `${'B'.repeat(43)}=`,
        payment_type: 'card',
        currency: 'TL',
        payment_amount: '49900',
        test_mode: '1',
      });
      const lateResult = await callbackRepo.apply({callback: lateCallback});
      assert.deepEqual(lateResult, {
        kind: 'applied',
        orderId: activeOrderId,
        paymentStatus: 'paid',
      });
      const finalizedAnonOrder = await firestore
        .collection(ANONYMIZED_ORDERS_COLLECTION)
        .doc(activeOrderId)
        .get();
      assert.equal(finalizedAnonOrder.data()?.paymentStatus, 'paid');

      assert.equal((await otherRef.get()).exists, true);
      assert.equal(
        (await otherRef.collection('sessions').doc('session_other').get()).exists,
        true,
      );
      assert.equal(
        (await otherRef.collection('orders').doc(otherOrderId).get()).exists,
        true,
      );
      assert.equal(
        (await firestore.collection('_paytrMerchantOrders').doc(otherMerchantOid).get()).exists,
        true,
      );
      assert.equal(
        (await firestore.collection('_paymentSessionIdempotency').doc(otherHash).get()).exists,
        true,
      );
    } finally {
      await firestore.recursiveDelete(firestore.collection('users').doc(targetUid));
      await firestore.recursiveDelete(firestore.collection('users').doc(otherUid));
      for (const orderId of [paidOrderId, activeOrderId]) {
        if (orderId.length > 0) {
          await firestore.recursiveDelete(
            firestore.collection(ANONYMIZED_ORDERS_COLLECTION).doc(orderId),
          );
        }
      }
      for (const merchantOid of [paidMerchantOid, activeMerchantOid, otherMerchantOid]) {
        await firestore
          .collection('_paytrMerchantOrders')
          .doc(merchantOid)
          .delete()
          .catch(() => undefined);
      }
      for (const hash of [paidHash, activeHash, otherHash]) {
        await firestore
          .collection('_paymentSessionIdempotency')
          .doc(hash)
          .delete()
          .catch(() => undefined);
      }
      await deleteApp(app);
    }
  },
);

test(
  'deleteUserData + Firebase Auth deletion removes user account and all Firestore subcollections',
  {skip: firestoreEmulatorHost === undefined || authEmulatorHost === undefined},
  async () => {
    const {deleteApp, initializeApp} = await import('firebase-admin/app');
    const {getAuth} = await import('firebase-admin/auth');
    const {getFirestore, Timestamp} = await import('firebase-admin/firestore');
    const {deleteUserFirestoreData} = await import(
      '../src/account/delete_user_data.ts'
    );

    const projectId = process.env.GCLOUD_PROJECT ?? 'demo-pea';
    const app = initializeApp({projectId}, `delete-auth-user-${Date.now()}`);
    const auth = getAuth(app);
    const firestore = getFirestore(app);
    const createdUser = await auth.createUser({});
    const uid = createdUser.uid;

    try {
      const userRef = firestore.collection('users').doc(uid);
      const now = Timestamp.fromMillis(1_700_000_000_000);
      await userRef.collection('sessions').doc('s1').set({id: 's1', createdAt: now});
      await userRef
        .collection('rewards')
        .doc('achievement:first_reliable_analysis')
        .set({id: 'achievement:first_reliable_analysis', ownerId: uid});

      await deleteUserFirestoreData(firestore, uid);
      await auth.deleteUser(uid);

      assert.equal((await userRef.listCollections()).length, 0);
      await assert.rejects(
        () => auth.getUser(uid),
        (error: unknown) =>
          typeof error === 'object' &&
          error !== null &&
          'code' in error &&
          (error as {code?: unknown}).code === 'auth/user-not-found',
      );
    } finally {
      await firestore.recursiveDelete(firestore.collection('users').doc(uid));
      await auth.deleteUser(uid).catch(() => undefined);
      await deleteApp(app);
    }
  },
);
