// has to come first, dependencies use `globalThis` on import
import './globalThis'

// @ts-ignore
import { Elm } from '../../elm/Main.elm'

import log from './log'

import './types/globals'
import Lia from './types/lia.d'

import 'abortcontroller-polyfill/dist/abortcontroller-polyfill-only.js'

import { Connector } from '../connectors/Base/index'

import '../webcomponents/tooltip/index'
import '../webcomponents/modal'
import './combobox'
import './matrix'

// Services
import Console from './service/Console'
import Database from './service/Database'
// import Local from './service/Local'
import { Service as Resource } from './service/Resource'
import Script from './service/Script'
import Share from './service/Share'
import Slide from './service/Slide'
import Swipe from './service/Swipe'
// polyfill: turns touch gestures into HTML5 drag & drop events (Drop quizzes / surveys)
import { enableDragDropTouch } from '@dragdroptouch/drag-drop-touch'
import Sync from './service/Sync'
import * as TTS from './service/TTS'
import * as Narrator from './service/Narrator'
import Translate from './service/Translate'
import Zip from './service/Zip'
import Torrent from './service/Torrent'
import Nostr from './service/Nostr'
import Parent from './service/Parent'

// ----------------------------------------------------------------------------
// GLOBAL INITIALIZATION
import * as GLOBALS from './init'
// TODO: CHECK window.LIA.defaultCourse functionality
GLOBALS.initGlobals()
window.LIA.injectResposivevoice = TTS.inject
window.LIA.narrator = Narrator.api

// Browsers show the focus ring of text fields also after a click. For .lia-input
// it shall only appear on keyboard focus, see _elements.input.scss. An attribute,
// because the settings overwrite the className of <html>.
let mouseFocus = false
document.addEventListener('mousedown', () => (mouseFocus = true), true)
document.addEventListener('keydown', () => (mouseFocus = false), true)
document.addEventListener(
  'focusin',
  () =>
    mouseFocus
      ? document.documentElement.setAttribute('data-mouse-focus', '')
      : document.documentElement.removeAttribute('data-mouse-focus'),
  true
)

if (typeof queueMicrotask !== 'function') {
  window.queueMicrotask = function (callback) {
    Promise.resolve().then(callback)
  }
}

// ----------------------------------------------------------------------------
export class LiaScript {
  private app: any
  public connector: Connector
  public sync?: any

  constructor(
    connector: Connector,
    {
      allowSync = false,
      debug = false,
      courseUrl = null,
      script = null,
      hideURL = false,
      hasShareAPI = undefined,
    }: {
      allowSync?: boolean
      debug?: boolean
      courseUrl?: string | null
      script?: string | null
      hideURL?: boolean
      hasShareAPI?: boolean | null
    } = {}
  ) {
    window.LIA.debug = debug

    if (hasShareAPI === undefined) {
      hasShareAPI = Share.isSupported()
    }

    this.app = Elm.Main.init({
      //node: elem,
      flags: {
        courseUrl: window.LIA.defaultCourseURL || courseUrl,
        script: script,
        settings: connector.getSettings(),
        seed: Math.round(Math.random() * 10000000),
        screen: {
          width: window.innerWidth,
          height: window.innerHeight,
        },
        hasShareAPI,
        isFullscreen: !!document.fullscreenElement,
        hasIndex: connector.hasIndex(),
        sync: {
          support: Sync.supported,
          enabled: allowSync,
        },
        hideURL: hideURL,
      },
    })

    this.app.ports.copyToClipboard.subscribe((text: string) => {
      try {
        navigator.clipboard.writeText(text)
      } catch (e) {
        console.warn('Failed to copy: ', e instanceof Error ? e.message : e)
      }
    })

    const sendTo = this.app.ports.event2elm.send

    const sender = function (msg: Lia.Event) {
      if (msg.reply) {
        if (window.LIA.debug) {
          log.info(`LIA <<< (${msg.track}) :`, msg.message)
        }
        // classroom code is drawn at once (patched elm/core), otherwise the
        // editor lags behind Yjs and local edits land at wrong positions
        sendTo(msg, msg.service === 'sync' && msg.message.param?.cmd === 'code')
      }
    }

    window.LIA.send = sender

    this.connector = connector

    this.initEventSystem(
      document.body,
      (fn) => {
        this.app.ports.event2js.subscribe(fn)
        this.app.ports.event2js_.subscribe(fn)
      },
      sender
    )

    let self = this

    window.LIA.img.load = (src: string, width: number, height: number) => {
      self.app.ports.media.send([src, width, height])
    }
    window.LIA.img.click = (url: string) => {
      // abuse media port to open modals
      if (document.getElementsByClassName('lia-modal').length === 0) {
        self.app.ports.media.send([url, null, null])
      }
    }
    window.LIA.showFootnote = (key: string) => {
      self.app.ports.footnote.send(key)
    }

    let SLIDE = -1
    window.LIA.goto = (slide: number) => {
      if (slide !== SLIDE) {
        SLIDE = slide

        sender({
          reply: true,
          track: [['goto', -1]],
          service: '',
          message: {
            cmd: 'goto',
            param: slide,
          },
        })
      }
    }

    // port to jit compiler
    window.LIA.jit = this.app.ports.jit.send
    window.LIA.compile = this.app.ports.compile.send

    window.LIA.gotoLine = function (line: number) {
      sender({
        reply: true,
        track: [['gotoLine', -1]],
        service: '',
        message: {
          cmd: 'gotoLine',
          param: line,
        },
      })
    }

    window.LIA.gotoNext = () => {
      sender({
        reply: true,
        track: [['goto', -1]],
        service: '',
        message: {
          cmd: 'next',
          param: null,
        },
      })
    }

    window.LIA.gotoPrevious = () => {
      sender({
        reply: true,
        track: [['goto', -1]],
        service: '',
        message: {
          cmd: 'prev',
          param: null,
        },
      })
    }
  }

  reset() {
    this.app.ports.event2elm.send({
      track: [
        {
          topic: 'reset',
          id: null,
        },
      ],
      message: null,
    })
  }

  initEventSystem(
    elem: HTMLElement,
    jsSubscribe: (fn: (_: Lia.Event) => void) => void,
    elmSend: Lia.Send
  ) {
    log.info('initEventSystem')

    Database.init(elmSend, this.connector)
    // Local.init(elmSend, Database)
    TTS.Service.init(elmSend)
    Script.init(elmSend)
    Swipe.init(elem, elmSend)
    // press-hold mode: a quick swipe over a draggable element must scroll,
    // only a long press starts a drag & drop (see LiaScript/LiaScript#315)
    enableDragDropTouch(elem, document, { isPressHoldMode: true })
    // Chrome on Android tablets starts its own drag on long press and cancels
    // the touch, which aborts the polyfill's drag: on touch only the polyfill drags
    let touching = false
    const track = (e: TouchEvent) => (touching = e.touches.length > 0)
    const opt = { capture: true, passive: true }
    elem.addEventListener('touchstart', track, opt)
    elem.addEventListener('touchend', track, opt)
    elem.addEventListener('touchcancel', track, opt)
    elem.addEventListener(
      'dragstart',
      e => {
        if (e.isTrusted && touching) e.preventDefault()
      },
      true
    )
    Translate.init(elmSend)
    Sync.init(elmSend, Database)
    Zip.init(elmSend)
    Resource.init(elmSend)
    Torrent.init(elmSend, Database)
    Nostr.init(elmSend)
    Parent.init(elmSend)

    let connector = this.connector
    jsSubscribe((event: Lia.Event) => {
      // every event Elm sends to JS, read-only, for hosts like the DevServer
      window.dispatchEvent(new CustomEvent('lia:event', { detail: event }))

      if (window.LIA.debug)
        log.info(
          `LIA >>> (${JSON.stringify(event.track)})`,
          event.service,
          event.message
        )

      switch (event.service) {
        case Database.PORT:
          Database.handle(event)
          break

        case Slide.PORT:
          if (event.message.param.slide) {
            // store the current slide number within the backend
            connector.slide(event.message.param.slide)
          }
          Slide.handle(event)
          break

        case TTS.Service.PORT:
          TTS.Service.handle(event)
          break

        case Script.PORT:
          Script.handle(event)
          break

        case Console.PORT:
          Console.handle(event)
          break

        case Sync.PORT:
          Sync.handle(event)
          break

        case Share.PORT:
          Share.handle(event)
          break

        case Resource.PORT:
          Resource.handle(event)
          break

        case Translate.PORT:
          Translate.handle(event)
          break

        // case Local.PORT:
        //   Local.handle(event)
        //   break

        case Zip.PORT:
          Zip.handle(event)
          break

        case Torrent.PORT:
          Torrent.handle(event)
          break

        case Nostr.PORT:
          Nostr.handle(event)
          break

        case Parent.PORT:
          Parent.handle(event)
          break

        default:
          console.warn('Unknown Service => ', event)
      }
    })
  }
}

/* case Port.RESET: {
     self.connector.reset()
     window.location.reload()
     break
   }
*/
