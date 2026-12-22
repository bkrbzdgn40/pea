import {
  FieldValue,
  type DocumentData,
  type DocumentReference,
  type Firestore,
  type WriteBatch,
} from 'firebase-admin/firestore';
import {HttpsError} from 'firebase-functions/v2/https';

// KARAR GEREKLİ: Anonimleştirilmiş sipariş (_anonymizedOrders) ve PayTR eşleştirme
// (_paytrMerchantOrders) kayıtları için yasal saklama süresi (ör. VUK 5 yıl / TTK 10 yıl)
// ve otomatik temizleme (TTL/scheduled purge) politikası netleştirilmeli.
// KARAR GEREKLİ: Ödemesi tamamlanmamış / başarısız siparişlerin (not_started / failed)
// _anonymizedOrders altında saklanması yerine tamamen silinip silinmeyeceği belirlenmeli.
// KARAR GEREKLİ: Canlı e-Arşiv/fatura kesilecek siparişlerde müşteri fatura bilgilerinin
// ayrı kısıtlı muhasebe arşivinde tutulup tutulmayacağı hukuk/mali müşavir ile kararlaştırılmalı.
export const ANONYMIZED_ORDERS_COLLECTION = '_anonymizedOrders';

export const DELETED_USER_SUBCOLLECTIONS = [
  'achievementEvents',
  'activityDays',
  'foodAnalysisUsage',
  'goals',
  'orders',
  'orders/paymentAttempts',
  'orders/paymentEvents',
  'progressContributions',
  'rewards',
  'sessions',
  'sessions/reps',
] as const;

export const ANONYMIZED_OR_CLEANED_TOP_LEVEL_COLLECTIONS = [
  '_paymentSessionIdempotency',
  '_paytrMerchantOrders',
] as const;

export interface DeleteUserDataRequestLike {
  readonly auth?: {
    readonly uid?: unknown;
  } | null | undefined;
  readonly data?: unknown;
}

export interface DeleteUserFirestoreResult {
  readonly anonymizedOrderCount: number;
  readonly anonymizedMerchantOrderCount: number;
  readonly cleanedIdempotencyCount: number;
}

export interface DeleteUserDataResponse {
  readonly status: 'deleted';
}

export interface DeleteUserDataHandlerDependencies {
  readonly deleteUserFirestoreData: (
    uid: string,
  ) => Promise<DeleteUserFirestoreResult>;
  readonly logInfo?: (message: string, context: Record<string, unknown>) => void;
  readonly logError?: (message: string, context: Record<string, unknown>) => void;
}

const FIRESTORE_BATCH_WRITE_LIMIT = 400;

export function extractAuthenticatedUid(
  request: DeleteUserDataRequestLike,
): string {
  const rawUid = request.auth?.uid;
  if (typeof rawUid !== 'string') {
    throw new HttpsError('unauthenticated', 'Authentication is required.');
  }

  const trimmedUid = rawUid.trim();
  if (
    trimmedUid.length === 0 ||
    trimmedUid !== rawUid ||
    trimmedUid.includes('/')
  ) {
    throw new HttpsError('unauthenticated', 'Authenticated uid is invalid.');
  }

  if (!isEmptyCallablePayload(request.data)) {
    throw new HttpsError(
      'invalid-argument',
      'deleteUserData does not accept parameters.',
    );
  }

  return trimmedUid;
}

export function createDeleteUserDataHandler(
  dependencies: DeleteUserDataHandlerDependencies,
) {
  return async (
    request: DeleteUserDataRequestLike,
  ): Promise<DeleteUserDataResponse> => {
    const uid = extractAuthenticatedUid(request);

    try {
      const result = await dependencies.deleteUserFirestoreData(uid);
      dependencies.logInfo?.('Deleted user Firestore data', {
        uid,
        ...result,
      });
      return {status: 'deleted'};
    } catch (error) {
      if (error instanceof HttpsError) {
        throw error;
      }

      dependencies.logError?.('Failed to delete user Firestore data', {
        uid,
        errorName: error instanceof Error ? error.name : 'UnknownError',
      });
      throw new HttpsError('internal', 'Account data could not be deleted.');
    }
  };
}

export async function deleteUserFirestoreData(
  firestore: Firestore,
  uid: string,
): Promise<DeleteUserFirestoreResult> {
  if (uid.trim().length === 0 || uid !== uid.trim() || uid.includes('/')) {
    throw new Error('Invalid uid for Firestore deletion.');
  }

  const {
    anonymizedOrderCount,
    merchantOids,
    idempotencyHashes,
  } = await anonymizeUserOrders(firestore, uid);

  const anonymizedMerchantOrderCount = await anonymizeMerchantOrders(
    firestore,
    uid,
    merchantOids,
  );
  const cleanedIdempotencyCount = await cleanupIdempotencyRecords(
    firestore,
    uid,
    idempotencyHashes,
  );

  await firestore.recursiveDelete(firestore.collection('users').doc(uid));

  return {
    anonymizedOrderCount,
    anonymizedMerchantOrderCount,
    cleanedIdempotencyCount,
  };
}

async function anonymizeUserOrders(
  firestore: Firestore,
  uid: string,
): Promise<{
  readonly anonymizedOrderCount: number;
  readonly merchantOids: Set<string>;
  readonly idempotencyHashes: Set<string>;
}> {
  const userOrdersCollection = firestore
    .collection('users')
    .doc(uid)
    .collection('orders');
  const orderRefs = await userOrdersCollection.listDocuments();
  const batchWriter = new FirestoreBatchWriter(firestore);
  const merchantOids = new Set<string>();
  const idempotencyHashes = new Set<string>();
  let anonymizedOrderCount = 0;

  for (const orderRef of orderRefs) {
    const [orderSnapshot, attemptsSnapshot, eventsSnapshot] = await Promise.all([
      orderRef.get(),
      orderRef.collection('paymentAttempts').get(),
      orderRef.collection('paymentEvents').get(),
    ]);

    const orderData = orderSnapshot.data();
    const anonOrderRef = firestore
      .collection(ANONYMIZED_ORDERS_COLLECTION)
      .doc(orderRef.id);

    if (orderSnapshot.exists && orderData !== undefined) {
      if (
        typeof orderData.merchantOid === 'string' &&
        orderData.merchantOid.length > 0
      ) {
        merchantOids.add(orderData.merchantOid);
      }
      if (
        typeof orderData.idempotencyHash === 'string' &&
        orderData.idempotencyHash.length > 0
      ) {
        idempotencyHashes.add(orderData.idempotencyHash);
      }

      const anonymizedOrder = stripOrderPersonalData(orderData);
      await batchWriter.set(anonOrderRef, anonymizedOrder);
      anonymizedOrderCount += 1;
    }

    for (const attemptDoc of attemptsSnapshot.docs) {
      const attemptData = attemptDoc.data();
      if (
        typeof attemptData.merchantOid === 'string' &&
        attemptData.merchantOid.length > 0
      ) {
        merchantOids.add(attemptData.merchantOid);
      }
      await batchWriter.set(
        anonOrderRef.collection('paymentAttempts').doc(attemptDoc.id),
        stripAttemptPersonalData(attemptData),
      );
    }

    for (const eventDoc of eventsSnapshot.docs) {
      const eventData = eventDoc.data();
      if (
        typeof eventData.merchantOid === 'string' &&
        eventData.merchantOid.length > 0
      ) {
        merchantOids.add(eventData.merchantOid);
      }
      await batchWriter.set(
        anonOrderRef.collection('paymentEvents').doc(eventDoc.id),
        stripPaymentEventPersonalData(eventData),
      );
    }
  }

  await batchWriter.flush();
  return {
    anonymizedOrderCount,
    merchantOids,
    idempotencyHashes,
  };
}

async function anonymizeMerchantOrders(
  firestore: Firestore,
  uid: string,
  discoveredMerchantOids: Set<string>,
): Promise<number> {
  const merchantCollection = firestore.collection('_paytrMerchantOrders');
  const querySnapshot = await merchantCollection
    .where('ownerId', '==', uid)
    .get();
  const docsById = new Map<
    string,
    {readonly ref: DocumentReference; readonly data: DocumentData}
  >();

  for (const doc of querySnapshot.docs) {
    docsById.set(doc.id, {ref: doc.ref, data: doc.data()});
  }

  for (const merchantOid of discoveredMerchantOids) {
    if (docsById.has(merchantOid)) {
      continue;
    }
    const snapshot = await merchantCollection.doc(merchantOid).get();
    const data = snapshot.data();
    if (!snapshot.exists || data === undefined) {
      continue;
    }
    if (data.ownerId === undefined || data.ownerId === uid) {
      docsById.set(snapshot.id, {ref: snapshot.ref, data});
    }
  }

  const batchWriter = new FirestoreBatchWriter(firestore);
  let count = 0;

  for (const entry of docsById.values()) {
    const serverTimestamp = FieldValue.serverTimestamp();
    const rewrittenPaths = rewriteOrderPaths(entry.data, uid);
    await batchWriter.update(entry.ref, {
      ownerId: FieldValue.delete(),
      uid: FieldValue.delete(),
      userId: FieldValue.delete(),
      ...rewrittenPaths,
      anonymizedAt: serverTimestamp,
      updatedAt: serverTimestamp,
    });
    count += 1;
  }

  await batchWriter.flush();
  return count;
}

async function cleanupIdempotencyRecords(
  firestore: Firestore,
  uid: string,
  discoveredHashes: Set<string>,
): Promise<number> {
  const idempotencyCollection = firestore.collection('_paymentSessionIdempotency');
  const querySnapshot = await idempotencyCollection
    .where('ownerId', '==', uid)
    .get();
  const docsById = new Map<
    string,
    {readonly ref: DocumentReference; readonly data: DocumentData}
  >();

  for (const doc of querySnapshot.docs) {
    docsById.set(doc.id, {ref: doc.ref, data: doc.data()});
  }

  for (const hash of discoveredHashes) {
    if (docsById.has(hash)) {
      continue;
    }
    const snapshot = await idempotencyCollection.doc(hash).get();
    const data = snapshot.data();
    if (!snapshot.exists || data === undefined) {
      continue;
    }
    if (data.ownerId === undefined || data.ownerId === uid) {
      docsById.set(snapshot.id, {ref: snapshot.ref, data});
    }
  }

  const batchWriter = new FirestoreBatchWriter(firestore);
  let count = 0;

  for (const entry of docsById.values()) {
    const state = entry.data.state;
    if (state === 'finalized' || state === 'failed') {
      await batchWriter.delete(entry.ref);
    } else {
      const serverTimestamp = FieldValue.serverTimestamp();
      const rewrittenPaths = rewriteOrderPaths(entry.data, uid);
      await batchWriter.update(entry.ref, {
        ownerId: FieldValue.delete(),
        uid: FieldValue.delete(),
        userId: FieldValue.delete(),
        requestFingerprint: FieldValue.delete(),
        ...rewrittenPaths,
        anonymizedAt: serverTimestamp,
        updatedAt: serverTimestamp,
      });
    }
    count += 1;
  }

  await batchWriter.flush();
  return count;
}

function stripOrderPersonalData(data: DocumentData): Record<string, unknown> {
  const isTerminalPaymentState =
    data.paymentStatus === 'paid' ||
    data.paymentStatus === 'failed' ||
    data.paymentSessionState === 'completed' ||
    data.paymentSessionState === 'failed';

  const result: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(data)) {
    if (
      key === 'ownerId' ||
      key === 'uid' ||
      key === 'userId' ||
      key === 'customer' ||
      key === 'requestFingerprint' ||
      (isTerminalPaymentState && key === 'idempotencyHash')
    ) {
      continue;
    }
    result[key] = value;
  }
  result.anonymizedAt = FieldValue.serverTimestamp();
  return result;
}

function stripAttemptPersonalData(data: DocumentData): Record<string, unknown> {
  const result: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(data)) {
    if (
      key === 'ownerId' ||
      key === 'uid' ||
      key === 'userId' ||
      key === 'iframeToken' ||
      key === 'iframeUrl'
    ) {
      continue;
    }
    result[key] = value;
  }
  result.anonymizedAt = FieldValue.serverTimestamp();
  return result;
}

function stripPaymentEventPersonalData(
  data: DocumentData,
): Record<string, unknown> {
  const result: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(data)) {
    if (key === 'ownerId' || key === 'uid' || key === 'userId') {
      continue;
    }
    result[key] = value;
  }
  result.anonymizedAt = FieldValue.serverTimestamp();
  return result;
}

function rewriteOrderPaths(
  data: DocumentData,
  uid: string,
): Record<string, string> {
  const prefix = `users/${uid}/orders/`;
  const rewritten: Record<string, string> = {};

  if (typeof data.orderPath === 'string' && data.orderPath.startsWith(prefix)) {
    rewritten.orderPath = `${ANONYMIZED_ORDERS_COLLECTION}/${data.orderPath.slice(prefix.length)}`;
  }
  if (
    typeof data.attemptPath === 'string' &&
    data.attemptPath.startsWith(prefix)
  ) {
    rewritten.attemptPath = `${ANONYMIZED_ORDERS_COLLECTION}/${data.attemptPath.slice(prefix.length)}`;
  }
  return rewritten;
}

function isEmptyCallablePayload(data: unknown): boolean {
  if (data === undefined || data === null) {
    return true;
  }
  if (typeof data !== 'object' || Array.isArray(data)) {
    return false;
  }
  return Object.keys(data).length === 0;
}

class FirestoreBatchWriter {
  private readonly firestore: Firestore;
  private batch: WriteBatch;
  private pendingOperations = 0;

  constructor(firestore: Firestore) {
    this.firestore = firestore;
    this.batch = firestore.batch();
  }

  async set(
    ref: DocumentReference,
    data: Record<string, unknown>,
  ): Promise<void> {
    this.batch.set(ref, data);
    await this.incrementAndMaybeFlush();
  }

  async update(
    ref: DocumentReference,
    data: Record<string, unknown>,
  ): Promise<void> {
    this.batch.update(ref, data);
    await this.incrementAndMaybeFlush();
  }

  async delete(ref: DocumentReference): Promise<void> {
    this.batch.delete(ref);
    await this.incrementAndMaybeFlush();
  }

  async flush(): Promise<void> {
    if (this.pendingOperations === 0) {
      return;
    }
    await this.batch.commit();
    this.batch = this.firestore.batch();
    this.pendingOperations = 0;
  }

  private async incrementAndMaybeFlush(): Promise<void> {
    this.pendingOperations += 1;
    if (this.pendingOperations >= FIRESTORE_BATCH_WRITE_LIMIT) {
      await this.flush();
    }
  }
}
