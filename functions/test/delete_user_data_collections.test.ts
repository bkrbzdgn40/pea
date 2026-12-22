import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';

import {
  ANONYMIZED_OR_CLEANED_TOP_LEVEL_COLLECTIONS,
  ANONYMIZED_ORDERS_COLLECTION,
  DELETED_USER_SUBCOLLECTIONS,
} from '../src/account/delete_user_data.ts';

function findRepoRoot(startDir: string): string {
  let current = startDir;
  for (let depth = 0; depth < 8; depth += 1) {
    if (
      fs.existsSync(path.join(current, 'firestore.rules')) &&
      fs.existsSync(path.join(current, 'lib', 'core', 'firebase', 'firestore_paths.dart'))
    ) {
      return current;
    }
    const parent = path.dirname(current);
    if (parent === current) {
      break;
    }
    current = parent;
  }
  throw new Error(`Could not locate repository root from ${startDir}`);
}

function listTypeScriptFiles(dir: string): string[] {
  const results: string[] = [];
  for (const entry of fs.readdirSync(dir, {withFileTypes: true})) {
    const fullPath = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      results.push(...listTypeScriptFiles(fullPath));
    } else if (entry.isFile() && entry.name.endsWith('.ts')) {
      results.push(fullPath);
    }
  }
  return results;
}

function extractFirestoreRulesUserSubcollections(rulesSource: string): string[] {
  const lines = rulesSource.split(/\r?\n/);
  const discovered = new Set<string>();
  const matchStack: Array<{readonly segment: string; readonly depth: number}> = [];
  let braceDepth = 0;
  let insideUsersBlock = false;
  let usersBlockDepth = -1;

  for (const line of lines) {
    const matchLine = /^\s*match\s+\/([^/\s{]+)\/\{[^}]+\}\s*\{/.exec(line);
    if (matchLine !== null && matchLine[1] !== undefined) {
      const segment = matchLine[1];
      if (!insideUsersBlock && segment === 'users') {
        insideUsersBlock = true;
        usersBlockDepth = braceDepth + 1;
      } else if (insideUsersBlock) {
        const subPath = [...matchStack.map((item) => item.segment), segment].join('/');
        discovered.add(subPath);
        matchStack.push({segment, depth: braceDepth + 1});
      }
    }

    for (const ch of line) {
      if (ch === '{') {
        braceDepth += 1;
      } else if (ch === '}') {
        while (
          matchStack.length > 0 &&
          matchStack[matchStack.length - 1]!.depth === braceDepth
        ) {
          matchStack.pop();
        }
        if (insideUsersBlock && braceDepth === usersBlockDepth) {
          insideUsersBlock = false;
          usersBlockDepth = -1;
        }
        braceDepth -= 1;
      }
    }
  }

  return [...discovered].sort();
}

function extractDartUserSubcollections(dartPathsSource: string): string[] {
  const constants = new Map<string, string>();
  for (const match of dartPathsSource.matchAll(
    /static const ([A-Za-z0-9_]+)Subcollection = '([^']+)';/g,
  )) {
    const name = match[1];
    const value = match[2];
    if (name !== undefined && value !== undefined) {
      constants.set(name, value);
    }
  }

  const subcollections = new Set<string>();
  for (const [name, value] of constants.entries()) {
    if (name === 'reps') {
      assert.ok(
        dartPathsSource.includes(
          "return '${userSessionDoc(uid, sessionId)}/$repsSubcollection';",
        ),
        'Expected repsSubcollection to be nested under userSessionDoc.',
      );
      subcollections.add(`sessions/${value}`);
    } else {
      subcollections.add(value);
    }
  }
  return [...subcollections].sort();
}

function extractFunctionsCollectionNames(functionsSrcDir: string): string[] {
  const discovered = new Set<string>();
  for (const filePath of listTypeScriptFiles(functionsSrcDir)) {
    const source = fs.readFileSync(filePath, 'utf8');
    for (const match of source.matchAll(/\.collection\(\s*'([^']+)'\s*\)/g)) {
      if (match[1] !== undefined) {
        discovered.add(match[1]);
      }
    }
  }
  return [...discovered].sort();
}

test('deleteUserData covers every users/{uid} subcollection and user-linked top-level collection across rules, Dart paths, and Functions', () => {
  const repoRoot = findRepoRoot(import.meta.dirname);
  const rulesSource = fs.readFileSync(path.join(repoRoot, 'firestore.rules'), 'utf8');
  const dartPathsSource = fs.readFileSync(
    path.join(repoRoot, 'lib', 'core', 'firebase', 'firestore_paths.dart'),
    'utf8',
  );
  const functionsSrcDir = path.join(repoRoot, 'functions', 'src');
  const emulatorTestSource = fs.readFileSync(
    path.join(repoRoot, 'functions', 'test', 'delete_user_data.emulator.test.ts'),
    'utf8',
  );
  const claudeMdPath = path.join(repoRoot, 'CLAUDE.md');

  assert.equal(
    fs.existsSync(claudeMdPath),
    true,
    'CLAUDE.md must exist at repository root with account deletion rules.',
  );
  const claudeMd = fs.readFileSync(claudeMdPath, 'utf8');
  assert.ok(
    claudeMd.includes('deleteUserData') &&
      claudeMd.includes('delete_user_data.ts') &&
      claudeMd.includes('DELETED_USER_SUBCOLLECTIONS'),
    'CLAUDE.md must document the deleteUserData collection maintenance rule.',
  );

  const rulesUserSubcollections = extractFirestoreRulesUserSubcollections(rulesSource);
  const dartUserSubcollections = extractDartUserSubcollections(dartPathsSource);
  const functionsUserSubcollections = [
    'foodAnalysisUsage',
    'orders',
    'orders/paymentAttempts',
    'orders/paymentEvents',
  ];

  const expectedDeletedUserSubcollections = [
    ...new Set([
      ...rulesUserSubcollections,
      ...dartUserSubcollections,
      ...functionsUserSubcollections,
    ]),
  ].sort();

  assert.deepEqual(
    [...DELETED_USER_SUBCOLLECTIONS].sort(),
    expectedDeletedUserSubcollections,
  );

  // Guard against any unreviewed new .collection('...') added in functions/src.
  const allFunctionsCollections = extractFunctionsCollectionNames(functionsSrcDir);
  const accountedFunctionsCollections = new Set<string>([
    'users',
    ANONYMIZED_ORDERS_COLLECTION,
    ...ANONYMIZED_OR_CLEANED_TOP_LEVEL_COLLECTIONS,
    'foodAnalysisUsage',
    'orders',
    'paymentAttempts',
    'paymentEvents',
  ]);
  for (const collectionName of allFunctionsCollections) {
    assert.ok(
      accountedFunctionsCollections.has(collectionName),
      `Unaccounted Firestore collection '${collectionName}' found in functions/src; update delete_user_data.ts and CLAUDE.md.`,
    );
  }

  for (const subcollectionPath of DELETED_USER_SUBCOLLECTIONS) {
    const leafCollection = subcollectionPath.split('/').at(-1)!;
    assert.ok(
      emulatorTestSource.includes(leafCollection),
      `Expected emulator test delete_user_data.emulator.test.ts to cover subcollection '${subcollectionPath}'.`,
    );
  }
});
