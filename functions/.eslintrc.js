/**
 * ESLint config for Firebase Functions (Node 20)
 * - All rule keys quoted for consistency (fixes quote-props errors)
 * - Compatible with ESLint v8 + Google style
 */
module.exports = {
  env: { es2021: true, node: true },
  parserOptions: { ecmaVersion: 2020, sourceType: "script" },
  extends: ["eslint:recommended", "google"],
  rules: {
    /* Formatting */
    "quotes": ["error", "double", { allowTemplateLiterals: true }],
    "semi": ["error", "always"],
    "indent": ["error", 2, { SwitchCase: 1 }],
    "max-len": ["warn", { code: 100, ignoreStrings: true, ignoreTemplateLiterals: true }],
    "no-multiple-empty-lines": ["warn", { max: 2 }],
    "eol-last": ["error", "always"],

    /* Disable noisy style rules */
    "comma-dangle": "off",
    "operator-linebreak": "off",
    "object-curly-spacing": "off",
    "key-spacing": "off",
    "comma-spacing": "off",
    "keyword-spacing": "off",
    "space-before-blocks": "off",
    "require-jsdoc": "off",
    "valid-jsdoc": "off",

    /* Best Practices */
    "prefer-arrow-callback": "error",
    "no-var": "error",
    "prefer-const": "warn",
    "no-unused-vars": ["warn", { argsIgnorePattern: "^_" }],
    "no-console": "off",
    "eqeqeq": ["warn", "smart"],

    /* Node Specific */
    "no-restricted-globals": ["error", "name", "length"],
  },
  overrides: [
    {
      files: ["**/*.spec.js", "**/__tests__/**"],
      env: { mocha: true, jest: true },
      rules: { "no-unused-expressions": "off" },
    },
  ],
};
