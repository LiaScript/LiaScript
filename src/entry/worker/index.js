'use strict'

import { Elm } from '../../elm/Worker.elm'
import katex from 'katex'
// the bundled build, the source in katex/contrib would bring its own instance of katex
import 'katex/dist/contrib/mhchem.js'

const fs = require('fs')
const path = require('path')

/**
 * Check a LiaScript course for syntax problems, resolves to a list of
 * `{line, column, rule, message, hint, code}` sorted by line.
 *
 * Imported templates are loaded with `fetch` (http) or from disk, relative
 * paths are resolved against `base`. All formulas are rendered with KaTeX.
 */
function check(markdown, { base = process.cwd() } = {}) {
  return new Promise((resolve, reject) => {
    const app = Elm.Worker.init({ flags: { cmd: '' } })
    const lines = markdown.split('\n')
    const failed = []

    app.ports.helper.subscribe(async ([cmd, url]) => {
      if (cmd !== 'file') return

      let code = ''
      try {
        if (/^https?:\/\//.test(url)) {
          const response = await fetch(url)
          if (!response.ok) throw new Error(`HTTP ${response.status}`)
          code = await response.text()
        } else {
          code = fs.readFileSync(path.resolve(base, url), 'utf8')
        }
      } catch (e) {
        failed.push({ url, reason: e.message })
      }
      app.ports.input.send(['template', url, code])
    })

    app.ports.output.subscribe(([ok, json]) => {
      if (!ok) return reject(new Error(json))

      const result = JSON.parse(json)
      const problems = result.problems

      for (const { url, reason } of failed) {
        const line = lines.findIndex(l => l.includes(url)) + 1
        problems.push({
          line,
          column: 0,
          rule: 'import',
          message: `The template ${url} could not be loaded (${reason}).`,
          hint: 'Check the URL or the path, a template in a GitHub repository is imported by the raw link of its README.md.',
          code: lines[line - 1] || '',
        })
      }

      for (const { line, column, display, formula } of result.formulas) {
        try {
          katex.renderToString(formula, {
            throwOnError: true,
            displayMode: display,
            trust: true,
            strict: 'ignore',
            // like lia-formula: course macros only if the formula defines none itself, as a copy
            macros: /\\(gdef|xdef|global|def)\b/.test(formula)
              ? undefined
              : { ...result.macros },
          })
        } catch (e) {
          problems.push({
            line,
            column,
            rule: 'katex',
            message: e.message,
            hint: 'The formula is rendered with KaTeX, which supports most of LaTeX math, see https://katex.org/docs/supported.html',
            code: lines[line - 1] || '',
          })
        }
      }

      resolve(problems.sort((a, b) => a.line - b.line || a.column - b.column))
    })

    app.ports.input.send(['check', markdown])
  })
}

module.exports = Elm.Worker
module.exports.check = check
