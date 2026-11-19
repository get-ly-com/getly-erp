// Loaded with: node --import ./tests/_alias.mjs --test tests/
import { register } from 'node:module';
register('./_alias-hooks.mjs', import.meta.url);
