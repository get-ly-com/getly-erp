// Bug-finding rules only: things that are almost always mistakes. Style is Prettier's job, and only for new
// files (scripts/format-new.mjs). Errors fail CI; warnings are older habits to clean up as files are touched.
import reactHooks from 'eslint-plugin-react-hooks';
import tseslint from 'typescript-eslint';

const bugRules = {
  'constructor-super': 'error',
  'for-direction': 'error',
  'getter-return': 'error',
  'no-class-assign': 'error',
  'no-compare-neg-zero': 'error',
  'no-const-assign': 'error',
  'no-debugger': 'error',
  'no-dupe-args': 'error',
  'no-dupe-else-if': 'error',
  'no-dupe-keys': 'error',
  'no-duplicate-case': 'error',
  'no-eval': 'error',
  'no-func-assign': 'error',
  'no-import-assign': 'error',
  'no-invalid-regexp': 'error',
  'no-obj-calls': 'error',
  'no-self-assign': 'error',
  'no-self-compare': 'error',
  'no-this-before-super': 'error',
  'no-unreachable': 'error',
  'no-unsafe-finally': 'error',
  'no-unsafe-negation': 'error',
  'no-unsafe-optional-chaining': 'error',
  'use-isnan': 'error',
  'valid-typeof': 'error',
};

// Some files carry disable comments for this rule. We do not install the Next.js plugin, and ESLint reports a
// comment that names an unknown rule as an error, so give it an empty rule to find.
const nextRuleNames = { rules: { 'no-img-element': { create: () => ({}) } } };

export default [
  {
    ignores: [
      '**/node_modules/**',
      '**/.next/**',
      '**/dist/**',
      '**/build/**',
      '.claude/worktrees/**',
      '.godmode*/**',
      '.phase-*/**',
      '.week*/**',
      'frontend/public/**',
      'frontend/next-env.d.ts',
      'mobile/android/**',
      'mobile/ios/**',
    ],
  },
  { linterOptions: { reportUnusedDisableDirectives: 'off' } },
  {
    files: ['**/*.{js,mjs,cjs,jsx,ts,tsx,mts}'],
    languageOptions: {
      parser: tseslint.parser,
      parserOptions: { ecmaFeatures: { jsx: true } },
    },
    plugins: { '@next/next': nextRuleNames, '@typescript-eslint': tseslint.plugin, 'react-hooks': reactHooks },
    rules: bugRules,
  },
  {
    files: ['frontend/**/*.{jsx,tsx,ts}'],
    rules: {
      'react-hooks/rules-of-hooks': 'error',
      'react-hooks/exhaustive-deps': 'warn',
    },
  },
];
