// Build step: marks ErpJoy's own wording in company screens (see scan.js). Other files pass through untouched.
const { scan, covers } = require('./scan');

module.exports = function wordsLoader(source) {
  return covers(this.resourcePath) ? scan(source, this.resourcePath).code : source;
};
