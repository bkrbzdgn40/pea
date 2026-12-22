import {FieldValue, type Firestore} from 'firebase-admin/firestore';
import {HttpsError} from 'firebase-functions/v2/https';

export const DAILY_FOOD_ANALYSIS_LIMIT = 20;
export const MAX_IMAGE_BASE64_LENGTH = 6_000_000;
export const MAX_NOTE_LENGTH = 300;

const geminiEndpoint =
  'https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent';
const geminiTimeoutMilliseconds = 30_000;
const allowedMimeTypes = ['image/jpeg', 'image/png', 'image/webp'];
const base64Pattern = /^[A-Za-z0-9+/]+={0,2}$/;

const systemPrompt = `Sen bir yemek analiz asistanısın. Fotoğraftaki yemekleri tespit et ve tahmini makro besin değerlerini JSON olarak döndür.

Kurallar:
- Porsiyonları gram cinsinden ARALIK olarak tahmin et (örn "150-200g").
- Makroları da ARALIK olarak ver.
- Emin olamadığın durumlarda "confidence" alanını "low" yap.
- Tıbbi/beslenme tavsiyesi verme; sadece tahmin sun.
- Kullanıcının verdiği notu dikkate al (ör. "az yağlı", "yarım porsiyon").`;

const rangeSchema = {
  type: 'OBJECT',
  properties: {
    min: {type: 'NUMBER'},
    max: {type: 'NUMBER'},
    unit: {type: 'STRING'},
  },
  required: ['min', 'max', 'unit'],
};

const responseSchema = {
  type: 'OBJECT',
  properties: {
    foods: {
      type: 'ARRAY',
      items: {
        type: 'OBJECT',
        properties: {
          name: {type: 'STRING'},
          portion_estimate: {type: 'STRING'},
        },
        required: ['name', 'portion_estimate'],
      },
    },
    protein: rangeSchema,
    carbs: rangeSchema,
    fat: rangeSchema,
    calories: rangeSchema,
    confidence: {type: 'STRING', enum: ['high', 'medium', 'low']},
    notes: {type: 'STRING'},
  },
  required: ['foods', 'protein', 'carbs', 'fat', 'calories', 'confidence'],
};

export interface FoodAnalysisInput {
  readonly imageBase64: string;
  readonly mimeType: string;
  readonly note: string;
}

export interface AnalyzeFoodRequestLike {
  readonly auth?: {readonly uid: string} | null | undefined;
  readonly data?: unknown;
}

export interface AnalyzeFoodDependencies {
  readonly reserveQuota: (uid: string) => Promise<boolean>;
  readonly requestAnalysis: (
    input: FoodAnalysisInput,
  ) => Promise<Record<string, unknown>>;
  readonly logError?: (message: string, context: Record<string, unknown>) => void;
}

export function createAnalyzeFoodHandler(dependencies: AnalyzeFoodDependencies) {
  return async (
    request: AnalyzeFoodRequestLike,
  ): Promise<Record<string, unknown>> => {
    const uid = request.auth?.uid;
    if (uid === undefined || uid.length === 0) {
      throw new HttpsError('unauthenticated', 'Authentication is required.');
    }
    const input = parseFoodAnalysisInput(request.data);

    try {
      if (!(await dependencies.reserveQuota(uid))) {
        throw new HttpsError(
          'resource-exhausted',
          'Daily food analysis limit reached.',
        );
      }
      return await dependencies.requestAnalysis(input);
    } catch (error) {
      if (error instanceof HttpsError) {
        throw error;
      }
      dependencies.logError?.('Food analysis failed', {
        uid,
        reason: error instanceof Error ? error.message : 'unknown',
      });
      throw new HttpsError('unavailable', 'Food analysis is unavailable.');
    }
  };
}

export function parseFoodAnalysisInput(data: unknown): FoodAnalysisInput {
  if (!isRecord(data)) {
    throw new HttpsError('invalid-argument', 'Request data is invalid.');
  }
  const {imageBase64, mimeType, note = ''} = data;
  if (
    typeof imageBase64 !== 'string' ||
    imageBase64.length > MAX_IMAGE_BASE64_LENGTH ||
    imageBase64.length % 4 !== 0 ||
    !base64Pattern.test(imageBase64)
  ) {
    throw new HttpsError('invalid-argument', 'Image is missing or invalid.');
  }
  if (typeof mimeType !== 'string' || !allowedMimeTypes.includes(mimeType)) {
    throw new HttpsError('invalid-argument', 'Image type is not supported.');
  }
  if (typeof note !== 'string' || note.length > MAX_NOTE_LENGTH) {
    throw new HttpsError('invalid-argument', 'Note is invalid.');
  }
  return {imageBase64, mimeType, note: note.trim()};
}

export async function reserveFoodAnalysisQuota(
  firestore: Firestore,
  uid: string,
  now: Date = new Date(),
): Promise<boolean> {
  const day = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Europe/Istanbul',
  }).format(now);
  const usageRef = firestore
    .collection('users')
    .doc(uid)
    .collection('foodAnalysisUsage')
    .doc('daily');

  return firestore.runTransaction(async (transaction) => {
    const usage = (await transaction.get(usageRef)).data();
    const count = usage?.day === day ? Number(usage.count) : 0;
    if (count >= DAILY_FOOD_ANALYSIS_LIMIT) {
      return false;
    }
    transaction.set(usageRef, {
      day,
      count: count + 1,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return true;
  });
}

export async function requestGeminiFoodAnalysis(
  input: FoodAnalysisInput,
  apiKey: string,
  fetchImplementation: typeof fetch = fetch,
): Promise<Record<string, unknown>> {
  const text =
    input.note.length > 0
      ? `${systemPrompt}\n\nKullanıcı notu: ${input.note}`
      : systemPrompt;
  const response = await fetchImplementation(geminiEndpoint, {
    method: 'POST',
    headers: {'content-type': 'application/json', 'x-goog-api-key': apiKey},
    body: JSON.stringify({
      contents: [
        {
          role: 'user',
          parts: [
            {text},
            {inline_data: {mime_type: input.mimeType, data: input.imageBase64}},
          ],
        },
      ],
      generationConfig: {
        responseMimeType: 'application/json',
        responseSchema,
        maxOutputTokens: 2048,
        temperature: 0.2,
      },
    }),
    signal: AbortSignal.timeout(geminiTimeoutMilliseconds),
  });
  if (!response.ok) {
    throw new Error(`Gemini returned HTTP ${response.status}.`);
  }
  return parseGeminiResponse(await response.json());
}

function parseGeminiResponse(body: unknown): Record<string, unknown> {
  const text = (
    body as {
      candidates?: Array<{content?: {parts?: Array<{text?: unknown}>}}>;
    } | null
  )?.candidates?.[0]?.content?.parts?.find(
    (part) => typeof part.text === 'string',
  )?.text;
  if (typeof text !== 'string') {
    throw new Error('Gemini returned no analysis.');
  }

  let result: unknown;
  try {
    result = JSON.parse(text);
  } catch {
    throw new Error('Gemini returned malformed JSON.');
  }
  if (!isFoodAnalysis(result)) {
    throw new Error('Gemini returned an unexpected analysis shape.');
  }
  return result;
}

function isFoodAnalysis(value: unknown): value is Record<string, unknown> {
  return (
    isRecord(value) &&
    Array.isArray(value.foods) &&
    value.foods.every(
      (food) =>
        isRecord(food) &&
        typeof food.name === 'string' &&
        typeof food.portion_estimate === 'string',
    ) &&
    [value.protein, value.carbs, value.fat, value.calories].every(
      (range) =>
        isRecord(range) &&
        typeof range.min === 'number' &&
        typeof range.max === 'number' &&
        typeof range.unit === 'string',
    ) &&
    typeof value.confidence === 'string' &&
    (value.notes === undefined || typeof value.notes === 'string')
  );
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}
