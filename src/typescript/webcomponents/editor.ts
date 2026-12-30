// @ts-ignore
import ace from 'ace-builds'
import "ace-builds/src-noconflict/ext-rtl";
import * as EDITOR from './editor-modes'
import type { AttachOptions, DebuggerHandle, ViewOptions } from 'ace-debugger'

// Debug sessions outlive their editors: Elm rebuilds the DOM of a slide on
// every visit, the session comes back through the `data-debug` key. A
// session of several files has an entry per editor.
type DebugSession = { handle: DebuggerHandle; options: ViewOptions; file: number }
const debuggers = new Map<string, DebugSession>()

// ACE bug: without ResizeObserver (KaiOS, Gecko 48) the font polling loop
// reschedules itself without storing the new timer, so destroy() cannot stop
// it and keeps every editor alive and measuring every 500ms.
const FontMetrics = ace.require('ace/layer/font_metrics').FontMetrics
const aceEvent = ace.require('ace/lib/event')
const preventParentScroll = ace.require('ace/lib/scroll').preventParentScroll
FontMetrics.prototype.$pollSizeChanges = function () {
  if (this.$pollSizeChangesTimer || this.$observer)
    return this.$pollSizeChangesTimer
  const poll = () => {
    this.checkForSizeChanges()
    this.$pollSizeChangesTimer = aceEvent.onIdle(poll, 500)
  }
  return (this.$pollSizeChangesTimer = aceEvent.onIdle(poll, 500))
}

import * as AceCollabExt from '@convergencelabs/ace-collab-ext'
import '@convergencelabs/ace-collab-ext/dist/css/ace-collab-ext.min.css'

type Update = {
  action: 'insert' | 'remove'
  index: number
  content: string
}

type Position = {
  row: number
  column: number
}

type Selection = [] | [number, number, number, number]

type Cursor = {
  id: string
  color: string
  position: Position
  selection: Selection
  name: string
}

function markerStyle(name: string): string {
  if (typeof name === 'string') {
    name =
      'ace_color_' +
      name
        .replace(/ /g, '')
        .replace(/\./g, '')
        .replace(/,/g, '_')
        .replace(/\(/g, '')
        .replace(/\)/g, '')
  }
  return name
}

function addMarker(color: string, name?: string | undefined) {
  if (!color) return

  const id = markerStyle(name || color)

  if (!document.head.querySelector('style#' + id)) {
    let node = document.createElement('style')
    // node.type ='text/css'
    node.id = id
    node.appendChild(
      document.createTextNode(
        `.${id} {
        position:absolute;
        background:${color};
        z-index:20
      }`
      )
    )
    document.getElementsByTagName('head')[0].appendChild(node)
  }
}

function throttle(
  cb: (
    change: Update[],
    cursor?: { position: Position; selection: Selection }
  ) => void,
  delay: number = 500
) {
  let storedChange: Update[] = []
  let storedCursor

  let timerID: number | null = null

  function checkStoredArgs() {
    if (storedChange.length > 0 || storedCursor) {
      cb(storedChange, storedCursor)
      storedChange = []
      storedCursor = undefined
    }

    timerID = null
  }

  return (
    change: Update | null,
    cursor?: { position: Position; selection: Selection }
  ) => {
    if (timerID) {
      window.clearTimeout(timerID)
    }

    if (cursor) {
      storedCursor = cursor
    }
    // text changes go out at once, a held back change is overwritten by the
    // next remote update and later applied at an outdated index
    if (change !== null) {
      storedChange.push(change)
      checkStoredArgs()
    } else {
      timerID = window.setTimeout(checkStoredArgs, delay)
    }
  }
}

/*
function debounce(cb: (_: any) => void, delay: number = 1000) {
  let storedArg: any | undefined
  let timerID: number | null = null

  function checkStoredArgs() {
    if (storedArg !== undefined) {
      cb(storedArg)
      storedArg = undefined
    }

    timerID = null
  }

  return (arg: any) => {
    if (timerID) {
      window.clearTimeout(timerID)
    }

    storedArg = arg
    timerID = window.setTimeout(checkStoredArgs, delay)
  }
}
*/

// ace options that are unknown to ace until their extension is loaded
const EXTENSION: { [option: string]: string } = {
  enableBasicAutocompletion: 'language_tools',
  enableLiveAutocompletion: 'language_tools',
  enableSnippets: 'language_tools',
  enableInlineAutocompletion: 'inline_autocomplete',
  hardWrap: 'hardwrap',
  spellcheck: 'spellcheck',
  useElasticTabstops: 'elastic_tabstops_lite',
}

const extensions: { [name: string]: Promise<void> } = {}

// Extensions are not bundled, ace loads them from the static ace files
// (basePath). An extension is only loaded if one of its options is enabled,
// options of extensions that are not loaded are dropped.
function withExtensions(options: { [option: string]: any }) {
  const loads: Promise<void>[] = []

  for (const option in options) {
    const ext = EXTENSION[option]
    if (ext && options[option] && !extensions[ext]) {
      extensions[ext] = new Promise((resolve) =>
        ace.config.loadModule('ace/ext/' + ext, () => resolve())
      )
    }
    if (ext && extensions[ext]) loads.push(extensions[ext])
  }

  return Promise.all(loads).then(() => {
    const known: { [option: string]: any } = {}
    for (const option in options) {
      if (!EXTENSION[option] || extensions[EXTENSION[option]])
        known[option] = options[option]
    }
    return known
  })
}

// "spellcheck hardWrap=80, tabSize=8" -> { spellcheck: true, hardWrap: 80, tabSize: 8 }
function parseOptions(value: string) {
  const options: { [option: string]: any } = {}

  for (const entry of value.split(/[\s,]+/).filter(Boolean)) {
    const [name, val] = entry.split('=')
    try {
      options[name] = val === undefined ? true : JSON.parse(val)
    } catch (e) {
      options[name] = val
    }
  }

  return options
}

customElements.define(
  'lia-editor',
  class LiaEditor extends HTMLElement {
    private _editor: any
    private _focus: boolean
    private _ariaLabel: string
    private _blockUpdate: boolean = false

    private _blockEvents: boolean = false
    private _debugger?: DebuggerHandle
    /** the index of this editor's file in its debug session */
    private _debugFile = 0
    /** the last `value`, it arrives after the connection */
    private _settingValue?: Promise<void>

    private cursorManager: any
    private selectManager: any
    private _cursors: Cursor[] = []
    private _catchCursorUpdates: boolean = false
    private cursorPosition?: Position
    private _keyBindings: {
      [key: string]: { bindKey: any; eventName: string }
    } = {}

    private model: {
      value: string
      theme: string
      mode: string
      shared: null | string
      showPrintMargin: boolean
      highlightActiveLine: boolean
      firstLineNumber: number
      tabSize: number
      useSoftTabs: boolean
      useWrapMode: boolean
      readOnly: boolean
      showCursor: boolean
      showGutter: boolean
      maxLines: number
      marker: string
      minLines: number
      annotations: string[]
      fontSize: string
      fontFamily: string
      enableKeyboardAccessibility: boolean
      enableBasicAutocompletion: boolean
      enableLiveAutocompletion: boolean
      enableSnippets: boolean
      aceOptions: string
      rtl: boolean
      rtlText: boolean
    }

    constructor() {
      super()

      ace.config.set('basePath', '.')

      this._focus = false
      this._ariaLabel = 'editor'

      // Set up default key bindings (maintaining backward compatibility)
      this._keyBindings = {
        'Ctrl-Enter': {
          bindKey: { win: 'Ctrl-Enter', mac: 'Command-Enter' },
          eventName: 'editorCtrlEnter',
        },
      }

      this.model = {
        value: '',
        theme: 'dreamweaver',
        mode: 'text',
        shared: null,
        showPrintMargin: true,
        highlightActiveLine: true,
        firstLineNumber: 1,
        tabSize: 4,
        useSoftTabs: true,
        useWrapMode: false,
        readOnly: false,
        showCursor: true,
        showGutter: true,
        maxLines: Infinity,
        marker: '',
        minLines: 1,
        annotations: [],
        fontSize: '1.5rem',
        fontFamily: 'var(--global-font-mono,)',
        enableKeyboardAccessibility: true,
        enableBasicAutocompletion: false,
        enableLiveAutocompletion: false,
        enableSnippets: false,
        aceOptions: '',
        rtl: false,
        rtlText: false,
      }

      let markers = {
        error: 'rgba(255,0,0,0.3)',
        warn: 'rgba(255,255,102,0.3)',
        debug: 'rgba(100,100,100,0.3)',
        info: 'rgba(0,255,0,0.3)',
        log: 'rgba(0,0,255,0.3)',
      }

      try {
        Object.entries(markers).forEach((entry) => {
          const [name, color] = entry
          addMarker(color, name)
        })
      } catch (e) {
        console.warn('ace.js => ', e)
      }
    }

    connectedCallback() {
      this._editor = ace.edit(this, {
        value: this.model.value,
        theme: 'ace/theme/' + this.model.theme,
        mode: EDITOR.getMode(this.model.mode),
        showPrintMargin: this.model.showPrintMargin,
        highlightActiveLine: this.model.highlightActiveLine,
        firstLineNumber: this.model.firstLineNumber,
        tabSize: this.model.tabSize,
        useSoftTabs: this.model.useSoftTabs,
        readOnly: this.model.readOnly,
        showGutter: this.model.showGutter,
        minLines: this.model.minLines,
        maxLines: this.model.maxLines,
        fontSize: this.model.fontSize,
        fontFamily: this.model.fontFamily,
        enableKeyboardAccessibility: this.model.enableKeyboardAccessibility,
        // @ts-expect-error rtl comes from ext-rtl, ace's types do not know it
        rtl: this.model.rtl,
        rtlText: this.model.rtlText,
      })

      // the author's options come last and can overwrite the defaults
      this.setOptions({
        enableBasicAutocompletion: this.model.enableBasicAutocompletion,
        enableLiveAutocompletion: this.model.enableLiveAutocompletion,
        enableSnippets: this.model.enableSnippets,
        ...parseOptions(this.model.aceOptions),
      })

      if (!this.model.showCursor) {
        this._editor.renderer.$cursorLayer.element.style.display = 'none'
      }

      this._editor.renderer.setScrollMargin(8, 8, 0, 0)

      this._editor.getSession().setUseWrapMode(this.model.useWrapMode)

      this._editor.setAutoScrollEditorIntoView(true)

      const dispatchUpdateEvent = throttle(
        (
          changes: Update[],
          cursor?: { position: Position; selection: Selection }
        ) => {
          if (changes.length > 0)
            this.dispatchEvent(
              new CustomEvent('editorUpdateEvent', {
                detail: changes,
              })
            )

          if (cursor)
            this.dispatchEvent(
              new CustomEvent('editorUpdateCursor', {
                detail: cursor,
              })
            )
        }
      )

      // Ace overwrites the textarea's aria-label on every focus, with
      // keyboard accessibility enabled it prefixes this label instead
      this._editor.setOption(
        'textInputAriaLabel',
        this.getAttribute('data-label') ||
          (this.model.readOnly ? 'Code-block' : 'Code-editor') +
            ' in ' +
            this.model.mode +
            ' mode'
      )

      if (!this.model.readOnly) {
        const runDispatch = (event: any) => {
          if (this._blockEvents) {
            return
          }

          this.model.value = this._editor.getValue()

          this.dispatchEvent(
            new CustomEvent('editorUpdate', {
              detail: this.model.value,
            })
          )

          if (!this.blockUpdate) {
            dispatchUpdateEvent({
              action: event.action,
              index: this._editor
                .getSession()
                .doc.positionToIndex(event.start, 0),
              content: event.lines.join('\n'),
            })
          }
        }

        const cursorDispatch = () => {
          if (this.catchCursorUpdates && this._editor) {
            const { start, end } = this._editor.getSelectionRange()
            const selection: Selection =
              start.row == end.row && start.column == end.column
                ? []
                : [start.row, start.column, end.row, end.column]

            this.cursorPosition = this._editor.selection.getCursor()

            if (this.cursorPosition) {
              dispatchUpdateEvent(null, {
                position: this.cursorPosition,
                selection,
              })
            }
          }
        }

        this._editor.on('change', runDispatch)
        this._editor.session.selection.on('changeCursor', cursorDispatch)

        // Apply any configured key bindings
        this.applyKeyBindings()
      }

      let self = this
      this._editor.on('focus', function () {
        self._focus = true
        self.dispatchEvent(new CustomEvent('editorFocus'))
      })

      this._editor.on('blur', function () {
        self._focus = false
        self.dispatchEvent(new CustomEvent('editorFocus'))
        self._editor.clearSelection()
      })

      this.setMarker()

      const session = this.debugKey && debuggers.get(this.debugKey)
      if (session)
        // the content comes with the pending `value`, the session needs it
        Promise.resolve(this._settingValue).then(() =>
          setTimeout(() => this.resumeDebugger(session), 0)
        )

      if (this._focus) {
        this.setFocus()
      }
    }

    disconnectedCallback() {
      const editor = this._editor
      if (!editor) return

      // ACE never removes these module-level listeners, the ShadyDOM polyfill
      // (KaiOS) stores every target on the function and keeps the editor alive
      editor.$mouseHandler?.$tooltip
        ?.getElement()
        .removeEventListener('wheel', preventParentScroll)
      for (const bar of [editor.renderer.scrollBarV, editor.renderer.scrollBarH])
        bar?.element.removeEventListener('mousedown', aceEvent.preventDefault)

      if (this.debugKey) this._debugger?.detach(this._debugFile)
      else this._debugger?.destroy()
      this._debugger = undefined

      // frees the worker, timers and listeners, a reconnect creates a new
      // editor from model.value
      editor.destroy()
      this._editor = undefined
    }

    /**
     * Attaches an ace-debugger session (breakpoints, stepping, variables), see
     * https://github.com/andre-dietrich/ace-debugger. A program of several
     * files names its `editors`, this one first, and their `files`. Toolbar
     * and panel go into the `.lia-code-debugger` slot of the code block,
     * above its terminal, unless `toolbarContainer`/`panelContainer` are
     * given. A previous debugger of these editors is destroyed. With a
     * `data-debug` key the session survives a slide change and reappears
     * in the new editors, without one it ends with the editor.
     */
    async attachDebugger(
      options: Omit<AttachOptions, 'ace'> & { editors?: LiaEditor[] }
    ): Promise<DebuggerHandle> {
      const { editors = [this], ...rest } = options
      if (editors.some((editor) => !editor._editor))
        throw new Error('lia-editor: not connected')
      const { attachDebugger } = await import('ace-debugger')
      const previous = new Set(
        editors.map((editor) =>
          editor.debugKey
            ? debuggers.get(editor.debugKey)?.handle
            : editor._debugger
        )
      )
      for (const handle of previous) handle?.destroy()

      const handle = attachDebugger(
        editors.map((editor) => editor._editor),
        { ace, ...this.debugView(rest) }
      )
      editors.forEach((editor, file) => {
        editor._debugger = handle
        editor._debugFile = file
        if (editor.debugKey)
          debuggers.set(editor.debugKey, { handle, options: rest, file })
      })
      return handle
    }

    private resumeDebugger(session: DebugSession) {
      if (!this._editor || this._debugger) return
      this._debugger = session.handle
      this._debugFile = session.file
      session.handle.attach(this._editor, {
        ...this.debugView(session.options),
        file: session.file,
      })
    }

    private get debugKey(): string | null {
      return this.getAttribute('data-debug')
    }

    private debugView<T extends ViewOptions>(options: T): T {
      const slot =
        this.closest('.lia-code')?.querySelector<HTMLElement>(
          '.lia-code-debugger'
        )
      return slot
        ? { toolbarContainer: slot, panelContainer: slot, ...options }
        : options
    }

    setOption(option: string, value: any) {
      /*if ((this.model[option] as any) == value) return

    this.model[option] = value
    */

      if (this._editor) {
        try {
          this._editor.setOption(option, value)
        } catch (e) {
          console.log(
            'Problem Ace: setOption ',
            option,
            value,
            ' => ',
            e.toString()
          )
        }
      }
    }

    get annotations() {
      return this.model.annotations
    }

    set annotations(list) {
      if (this.model.annotations === list) return

      if (list == null) this.model.annotations = []
      else this.model.annotations = list

      if (!this._editor) return

      try {
        this._editor.getSession().setAnnotations(this.model.annotations)
      } catch (e) {
        console.log(
          'Problem Ace: setAnnotations ',
          this.model.annotations,
          ' => ',
          e.toString()
        )
      }
    }

    get fontSize() {
      return this.model.fontSize
    }

    set fontSize(value: string) {
      if (this.model.fontSize !== value) {
        this.model.fontSize = value
        this.setOption('fontSize', value)
      }
    }

    get enableKeyboardAccessibility() {
      return this.model.enableKeyboardAccessibility
    }

    set enableKeyboardAccessibility(value: boolean) {
      if (this.model.enableKeyboardAccessibility !== value) {
        this.model.enableKeyboardAccessibility = value
        this.setOption('enableKeyboardAccessibility', value)
      }
    }

    get enableBasicAutocompletion() {
      return this.model.enableBasicAutocompletion
    }

    set enableBasicAutocompletion(value: boolean) {
      if (this.model.enableBasicAutocompletion !== value) {
        this.model.enableBasicAutocompletion = value
        this.setOptions({ enableBasicAutocompletion: value })
      }
    }

    get enableLiveAutocompletion() {
      return this.model.enableLiveAutocompletion
    }

    set enableLiveAutocompletion(value: boolean) {
      if (this.model.enableLiveAutocompletion !== value) {
        this.model.enableLiveAutocompletion = value
        this.setOptions({ enableLiveAutocompletion: value })
      }
    }

    get enableSnippets() {
      return this.model.enableSnippets
    }

    set enableSnippets(value: boolean) {
      if (this.model.enableSnippets !== value) {
        this.model.enableSnippets = value
        this.setOptions({ enableSnippets: value })
      }
    }

    // options that might require an extension, see EXTENSION
    setOptions(options: { [option: string]: any }) {
      if (!this._editor) return

      withExtensions(options).then((known) => this._editor.setOptions(known))
    }

    get aceOptions() {
      return this.model.aceOptions
    }

    set aceOptions(value: string) {
      if (this.model.aceOptions !== value) {
        this.model.aceOptions = value
        this.setOptions(parseOptions(value))
      }
    }

    get rtl() {
      return this.model.rtl
    }

    set rtl(value: boolean) {
      if (this.model.rtl !== value) {
        this.model.rtl = value
        this.setOption('rtl', value)
      }
    }

    get rtlText() {
      return this.model.rtlText
    }

    set rtlText(value: boolean) {
      if (this.model.rtlText !== value) {
        this.model.rtlText = value
        this.setOption('rtlText', value)
      }
    }

    setMarker() {
      let Range = ace.require('ace/range').Range
      let value = this.model.marker
        .replace('\n', '')
        .split(';')
        .filter((e) => e !== '')

      for (let i = 0; i < value.length; i++) {
        let m = value[i]
          .trim()
          .split(' ')
          .map((e) => e.trim())
          .filter((e) => e !== '')

        addMarker(m[4])

        this._editor.session.addMarker(
          new Range(
            parseInt(m[0]),
            parseInt(m[1]),
            parseInt(m[2]),
            parseInt(m[3])
          ),
          markerStyle(m[4]),
          m[5] ? m[5] : 'fullLine'
        )
      }
    }

    get marker() {
      return this.model.marker
    }

    set marker(value) {
      this.model.marker = value
    }

    get firstLineNumber() {
      return this.model.firstLineNumber
    }

    set firstLineNumber(value: number) {
      if (this.model.firstLineNumber !== value) {
        this.model.firstLineNumber = value
        this.setOption('firstLineNumber', value)
      }
    }

    get highlightActiveLine() {
      return this.model.highlightActiveLine
    }

    set highlightActiveLine(value) {
      if (this.model.highlightActiveLine !== value) {
        this.model.highlightActiveLine = value
        this.setOption('highlightActiveLine', value)
      }
    }

    get maxLines() {
      return this.model.maxLines
    }

    set maxLines(value: number) {
      value = value < 0 ? Infinity : value
      if (this.model.maxLines !== value) {
        this.model.maxLines = value
        this.setOption('maxLines', value)
      }
    }

    get minLines() {
      return this.model.minLines
    }

    set minLines(value: number) {
      value = value < 0 ? 1 : value
      if (this.model.minLines !== value) {
        this.model.minLines = value
        this.setOption('minLines', value)
      }
    }

    get mode() {
      return this.model.mode
    }

    set mode(mode) {
      if (this.model.mode === mode) return

      this.model.mode = mode

      if (!this._editor) return

      try {
        this._editor.getSession().setMode(EDITOR.getMode(mode))
      } catch (e) {
        console.log('Problem Ace: setMode(', mode, ') => ', e.toString())
      }
    }

    get readOnly() {
      return this.model.readOnly
    }

    set readOnly(value: boolean) {
      if (this.model.readOnly !== value) {
        this.model.readOnly = value
        this.setOption('readOnly', value)
      }
    }

    get showCursor() {
      return this.model.showCursor
    }

    set showCursor(value: boolean) {
      if (this.model.showCursor !== value) {
        this.model.showCursor = value
        this.setOption('showCursor', value)
      }
    }

    get showGutter() {
      return this.model.showGutter
    }

    set showGutter(value: boolean) {
      if (this.model.showGutter !== value) {
        this.model.showGutter = value
        this.setOption('showGutter', value)
      }
    }

    get showPrintMargin() {
      return this.model.showPrintMargin
    }

    set showPrintMargin(value: boolean) {
      if (this.model.showPrintMargin !== value) {
        this.model.showPrintMargin = value
        this.setOption('showPrintMargin', value)
      }
    }

    get tabSize() {
      return this.model.tabSize
    }

    set tabSize(value: number) {
      if (this.model.tabSize !== value) {
        this.model.tabSize = value
        this.setOption('tabSize', value)
      }
    }

    get theme() {
      return this.model.theme
    }

    set theme(theme: string) {
      if (this.model.theme === theme || theme === '') return

      this.model.theme = theme

      if (!this._editor) return

      this._editor.setTheme('ace/theme/' + theme)
    }

    get useSoftTabs() {
      return this.model.useSoftTabs
    }

    set useSoftTabs(value: boolean) {
      if (this.model.useSoftTabs !== value) {
        this.model.useSoftTabs = value
        this.setOption('useSoftTabs', value)
      }
    }

    get useWrapMode() {
      return this.model.useWrapMode
    }

    set useWrapMode(value) {
      if (this.model.useWrapMode !== value) {
        this.model.useWrapMode = value
        this.setOption('useWrapMode', value)
      }
    }

    get value() {
      return this.model.value
    }

    async setValue(value: string) {
      const session = await this.getSession()

      this._blockEvents = true
      this.blockUpdate = true

      this.model.value = value

      // replace only the changed middle part, so ace shifts cursor and
      // selection like for a typed edit (remote edits in the classroom)
      const old = session.getValue()
      let start = 0
      while (start < old.length && old[start] === value[start]) start++
      let end = 0
      while (
        end < old.length - start &&
        end < value.length - start &&
        old[old.length - 1 - end] === value[value.length - 1 - end]
      )
        end++

      if (old !== value) {
        const doc = session.getDocument()
        const Range = ace.require('ace/range').Range
        session.replace(
          Range.fromPoints(
            doc.indexToPosition(start, 0),
            doc.indexToPosition(old.length - end, 0)
          ),
          value.slice(start, value.length - end)
        )
        // as before with session.setValue, no undo across replaced values
        session.getUndoManager().reset()
      }

      // replacing the text drops the gutter annotations, they were set before (e.g. on a version switch)
      session.setAnnotations(this.model.annotations)

      this._blockEvents = false
      this.blockUpdate = false
    }

    set value(value: string | [string, { column: number; row: number }]) {
      if (typeof value === 'string') {
        if (this.model.value !== value) {
          this._settingValue = this.setValue(value)
        }
      } else {
        const [text, position] = value
        if (this.model.value !== text) {
          this._settingValue = this.setValue(text).then(() => {
            this._editor.moveCursorToPosition(position)
          })
        }
      }
    }
    get blockUpdate() {
      //console.warn('Getting block of ->', this._blockUpdate)
      return this._blockUpdate
    }

    set blockUpdate(value: boolean) {
      //console.warn('Setting block to ->', value)
      this._blockUpdate = value
    }

    get catchCursorUpdates() {
      //console.warn('Getting block of ->', this._blockUpdate)
      return this._catchCursorUpdates
    }

    set catchCursorUpdates(value: boolean) {
      if (this._catchCursorUpdates !== value) {
        this._catchCursorUpdates = value
        this.setCursors()
      }
    }

    async getSession() {
      if (this._editor) {
        return Promise.resolve(this._editor.getSession()) // object already exists, return it immediately
      }

      const self = this
      return new Promise((resolve, reject) => {
        let elapsed = 0
        const checkExistence = setInterval(() => {
          elapsed += 100
          if (self._editor) {
            // check if the object exists
            clearInterval(checkExistence) // stop checking
            resolve(self._editor.getSession()) // return the object
          } else if (elapsed >= 1000) {
            clearInterval(checkExistence) // stop checking
            reject(null) // return null if object is not created after maxDelay
          }
        }, 100)
      })
    }

    /**
     * Initialize the collaborative cursors, if collaborative is set to true, otherwise delete the cursorManager.
     */
    async setCursors() {
      if (this._catchCursorUpdates) {
        if (!this.cursorManager) {
          const session = await this.getSession()
          this.cursorManager = new AceCollabExt.AceMultiCursorManager(session)

          this.selectManager = new AceCollabExt.AceMultiSelectionManager(
            session
          )

          for (let { id, name, color, position } of this._cursors) {
            this.cursorManager.addCursor(id, name, color, position)
          }
        }
      } else {
        if (this.cursorManager) {
          this.cursorManager.removeAll()
          this.selectManager.removeAll()
          delete this.cursorManager
        }
      }
    }

    get cursors() {
      return this._cursors
    }
    set cursors(value: Cursor[]) {
      if (this.cursorManager) {
        try {
          // delete all not existing cursors
          for (let oldCursor of this._cursors) {
            let remove = true
            for (let newCursor of value) {
              if (oldCursor.id == newCursor.id) {
                remove = false
                break
              }
            }

            if (remove) {
              this.cursorManager.removeCursor(oldCursor.id)
              try {
                this.selectManager.clearSelection(oldCursor.id)
              } catch (e) { }
              try {
                this.selectManager.removeSelection(oldCursor.id)
              } catch (e) { }
            }
          }

          for (let newCursor of value) {
            const oldCursor = this._cursors.find((c) => c.id == newCursor.id)

            if (!oldCursor) {
              this.cursorManager.addCursor(
                newCursor.id,
                newCursor.name,
                newCursor.color,
                newCursor.position
              )

              this.selectManager.addSelection(
                newCursor.id,
                newCursor.name,
                newCursor.color,
                this.toRange(newCursor.selection)
              )
            } else if (oldCursor.name !== newCursor.name) {
              // The library has no setLabel — remove and re-add to update the name
              this.cursorManager.removeCursor(newCursor.id)
              try { this.selectManager.clearSelection(newCursor.id) } catch (e) { }
              try { this.selectManager.removeSelection(newCursor.id) } catch (e) { }

              this.cursorManager.addCursor(
                newCursor.id,
                newCursor.name,
                newCursor.color,
                newCursor.position
              )

              this.selectManager.addSelection(
                newCursor.id,
                newCursor.name,
                newCursor.color,
                this.toRange(newCursor.selection)
              )
            } else {
              this.cursorManager.setCursor(newCursor.id, newCursor.position)
              try {
                this.selectManager.clearSelection(newCursor.id)
              } catch (e) { }
              this.selectManager.setSelection(
                newCursor.id,
                this.toRange(newCursor.selection)
              )
            }
          }
        } catch (e) {
          console.warn('ace error:', e.message)
        }
      }

      this._cursors = value
    }

    toRange(selection: [] | [number, number, number, number]) {
      if (selection.length === 0) return []

      let Range = ace.require('ace/range').Range
      const [start1, end1, start2, end2] = selection

      return [new Range(start1, end1, start2, end2)]
    }

    get focusing() {
      return this._focus
    }

    set focusing(value) {
      this._focus = value

      if (value) {
        this.setFocus()
      }
    }

    set addKeyBindingProp(value: {
      name: string
      bindKey: any
      eventName: string
    }) {
      this.addKeyBinding(value.name, value.bindKey, value.eventName)
    }

    set removeKeyBindingProp(name: string) {
      this.removeKeyBinding(name)
    }

    setFocus() {
      if (!this._editor) return

      try {
        this._editor.focus()
      } catch (e) {
        console.log('Problem Ace: focus => ', e.toString())
      }
    }

    /**
     * Return the current cursor position { row, column } or null if editor not ready
     */
    get cursorPos(): Position | null {
      if (!this._editor) return null

      try {
        return this._editor.getCursorPosition()
      } catch (e) {
        return null
      }
    }

    /**
     * Move the cursor to the provided position { row, column }.
     * If the editor is not yet initialized this is a no-op.
     */
    set cursorPos(position: Position) {
      if (!this._editor || !position) return

      console.log('Moving cursor to:', position)
      try {
        // focus the editor so the move is visible
        try {
          this._editor.focus()
        } catch (e) { }

        // move cursor and clear any selection
        this._editor.moveCursorToPosition(position)
        try {
          this._editor.clearSelection()
        } catch (e) { }
      } catch (e) {
        // swallow errors; best-effort cursor move
      }
    }

    /**
     * Apply all configured key bindings to the editor
     */
    private applyKeyBindings() {
      if (!this._editor || this.model.readOnly) return

      const self = this

      Object.entries(this._keyBindings).forEach(([name, config]) => {
        this._editor.commands.addCommand({
          name: name,
          bindKey: config.bindKey,
          exec: function (editor: any) {
            // dispatch the custom event for the binding
            self.dispatchEvent(new CustomEvent(config.eventName))

            // determine the key descriptor string (win or mac)
            let keyDesc = ''
            if (typeof config.bindKey === 'string') {
              keyDesc = config.bindKey
            } else if (
              config.bindKey &&
              (config.bindKey.win || config.bindKey.mac)
            ) {
              // prefer win descriptor, fallback to mac
              keyDesc = config.bindKey.win || config.bindKey.mac || ''
            }

            // Only insert a newline when the binding is an Enter variant
            // (e.g. 'Enter', 'Shift-Enter'). This avoids adding newlines for
            // navigation bindings like 'Up' / 'Down'.
            if (/Enter/i.test(keyDesc)) {
              try {
                if (name !== 'Ctrl-Enter') {
                  editor.insert('\n')
                }
              } catch (e) {
                // ignore errors
              }
            } else if (/Up/i.test(keyDesc)) {
              try {
                const cur = editor.getCursorPosition()
                const newRow = Math.max(0, cur.row - 1)
                let newCol = cur.column
                try {
                  const line = editor.getSession().getLine(newRow) || ''
                  newCol = Math.min(newCol, line.length)
                } catch (e) { }
                editor.moveCursorToPosition({ row: newRow, column: newCol })
                try {
                  editor.clearSelection()
                } catch (e) { }
              } catch (e) { }
            } else if (/Down/i.test(keyDesc)) {
              try {
                const cur = editor.getCursorPosition()
                const maxRow = Math.max(0, editor.getSession().getLength() - 1)
                const newRow = Math.min(maxRow, cur.row + 1)
                let newCol = cur.column
                try {
                  const line = editor.getSession().getLine(newRow) || ''
                  newCol = Math.min(newCol, line.length)
                } catch (e) { }
                editor.moveCursorToPosition({ row: newRow, column: newCol })
                try {
                  editor.clearSelection()
                } catch (e) { }
              } catch (e) { }
            }
          },
          readOnly: false,
        })
      })
    }

    /**
     * Get the current key bindings configuration
     */
    get keyBindings() {
      return { ...this._keyBindings }
    }

    /**
     * Set key bindings. Format:
     * {
     *   'commandName': {
     *     bindKey: { win: 'Ctrl-Enter', mac: 'Command-Enter' },
     *     eventName: 'editorCtrlEnter'
     *   }
     * }
     */
    set keyBindings(bindings: {
      [key: string]: { bindKey: any; eventName: string }
    }) {
      this._keyBindings = { ...bindings }

      if (this._editor && !this.model.readOnly) {
        // Remove old commands and apply new ones
        Object.keys(bindings).forEach((name) => {
          try {
            this._editor.commands.removeCommand(name)
          } catch (e) {
            // Command might not exist, ignore
          }
        })

        this.applyKeyBindings()
      }
    }

    /**
     * Add a single key binding
     */
    addKeyBinding(name: string, bindKey: any, eventName: string) {
      this._keyBindings[name] = { bindKey, eventName }

      if (this._editor && !this.model.readOnly) {
        const self = this
        this._editor.commands.addCommand({
          name: name,
          bindKey: bindKey,
          exec: function (editor: any) {
            self.dispatchEvent(new CustomEvent(eventName))

            let keyDesc = ''
            if (typeof bindKey === 'string') {
              keyDesc = bindKey
            } else if (bindKey && (bindKey.win || bindKey.mac)) {
              keyDesc = bindKey.win || bindKey.mac || ''
            }

            if (/Enter/i.test(keyDesc)) {
              try {
                editor.insert('\n')
              } catch (e) { }
            } else if (/Up/i.test(keyDesc)) {
              try {
                const cur = editor.getCursorPosition()
                const newRow = Math.max(0, cur.row - 1)
                let newCol = cur.column
                try {
                  const line = editor.getSession().getLine(newRow) || ''
                  newCol = Math.min(newCol, line.length)
                } catch (e) { }
                editor.moveCursorToPosition({ row: newRow, column: newCol })
                try {
                  editor.clearSelection()
                } catch (e) { }
              } catch (e) { }
            } else if (/Down/i.test(keyDesc)) {
              try {
                const cur = editor.getCursorPosition()
                const maxRow = Math.max(0, editor.getSession().getLength() - 1)
                const newRow = Math.min(maxRow, cur.row + 1)
                let newCol = cur.column
                try {
                  const line = editor.getSession().getLine(newRow) || ''
                  newCol = Math.min(newCol, line.length)
                } catch (e) { }
                editor.moveCursorToPosition({ row: newRow, column: newCol })
                try {
                  editor.clearSelection()
                } catch (e) { }
              } catch (e) { }
            }
          },
          readOnly: false,
        })
      }
    }

    /**
     * Remove a key binding
     */
    removeKeyBinding(name: string) {
      delete this._keyBindings[name]

      if (this._editor) {
        try {
          this._editor.commands.removeCommand(name)
        } catch (e) {
          // Command might not exist, ignore
        }
      }
    }
  }
)
