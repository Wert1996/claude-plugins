// osascript -l JavaScript chart.js in.json out.png : draws one line or bar chart, no dependencies
ObjC.import('AppKit')

const W = 800, SCALE = 2
let H = 450
const INK = '#191919', MUTED = '#666666', GRID = '#e6e6e6', SURFACE = '#ffffff'
const SERIES = ['#257de0', '#f47230', '#00b894', '#f2a600']

const color = (hex, a) => {
  const n = parseInt(hex.slice(1), 16)
  return $.NSColor.colorWithSRGBRedGreenBlueAlpha((n >> 16) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255, a === undefined ? 1 : a)
}
const attrs = (size, hex, bold) => {
  const d = $.NSMutableDictionary.alloc.init
  d.setObjectForKey(bold ? $.NSFont.boldSystemFontOfSize(size) : $.NSFont.systemFontOfSize(size), $.NSFontAttributeName)
  d.setObjectForKey(color(hex), $.NSForegroundColorAttributeName)
  return d
}
const width = (s, a) => $(s).sizeWithAttributes(a).width
const fit = (s, a, max) => {
  if (width(s, a) <= max) return s
  while (s.length > 1 && width(s + '…', a) > max) s = s.slice(0, -1)
  return s.trimEnd() + '…'
}
// y counts down from the top; align: 0 left, 0.5 centre, 1 right
const text = (s, x, y, a, align) => {
  const size = $(s).sizeWithAttributes(a)
  $(s).drawAtPointWithAttributes($.NSMakePoint(x - size.width * (align || 0), H - y - size.height), a)
}
const line = (x1, y1, x2, y2, hex, w, dash) => {
  const p = $.NSBezierPath.bezierPath
  p.moveToPoint($.NSMakePoint(x1, H - y1))
  p.lineToPoint($.NSMakePoint(x2, H - y2))
  p.lineWidth = w
  // dashes are drawn by hand: the bridge can't pass a C float array
  if (!dash) { color(hex).setStroke; p.stroke; return }
  for (let x = x1; x < x2; x += 10) line(x, y1, Math.min(x + 6, x2), y2, hex, w)
}
const dot = (x, y, r, hex) => {
  color(hex).setFill
  $.NSBezierPath.bezierPathWithOvalInRect($.NSMakeRect(x - r, H - y - r, 2 * r, 2 * r)).fill
}

const step = (span, count) => {
  const raw = span / count, mag = Math.pow(10, Math.floor(Math.log10(raw)))
  return [1, 2, 2.5, 5, 10].map(m => m * mag).find(s => s >= raw * 0.999)
}
const number = v => {
  const a = Math.abs(v)
  if (a >= 1e9) return +(v / 1e9).toPrecision(3) + 'B'
  if (a >= 1e6) return +(v / 1e6).toPrecision(3) + 'M'
  if (a >= 1e4) return +(v / 1e3).toPrecision(3) + 'k'
  return String(a >= 100 ? Math.round(v) : +v.toPrecision(3))
}
// round local times, about 4 to 7 of them
const timeTicks = (a, b) => {
  const M = 6e4, D = 864e5
  const s = [1, 2, 5, 10, 15, 30, 60, 120, 180, 360, 720].map(m => m * M).concat([1, 2, 7, 14, 30, 90, 365].map(d => d * D)).find(s => (b - a) / s <= 7) || 365 * D
  const shift = new Date(a).getTimezoneOffset() * M, out = []
  for (let t = Math.ceil((a - shift) / s) * s + shift; t <= b; t += s) out.push(t)
  return out
}
const isNum = v => typeof v === 'number' && isFinite(v)
const pad = n => String(n).padStart(2, '0')
const MONTHS = 'Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec'.split(' ')

function drawLines(c, top, unit) {
  const series = c.series
  if (!Array.isArray(series) || !series.length || series.length > 4) throw Error('series must hold 1 to 4 lines')
  let timed = true
  const lines = series.map(s => {
    const pts = (s.points || []).map(([x, y]) => {
      if (typeof x === 'number') timed = false
      return [typeof x === 'number' ? x : Date.parse(x), y]
    })
    if (pts.some(p => !isNum(p[0]) || (p[1] !== null && !isNum(p[1])))) throw Error('points must be [time or number, number or null]')
    if (pts.filter(p => p[1] !== null).length < 2) throw Error('each line needs at least 2 points')
    return { name: String(s.name || ''), pts: pts.sort((a, b) => a[0] - b[0]) }
  })
  const all = lines.flatMap(l => l.pts), ys = all.map(p => p[1]).filter(isNum)
  const limit = c.limit && isNum(c.limit.value) ? c.limit : null
  if (limit) ys.push(limit.value)
  const x0 = Math.min(...all.map(p => p[0])), x1 = Math.max(...all.map(p => p[0]))
  if (x0 === x1) throw Error('all points share one x value')
  const low = Math.min(0, ...ys), high = Math.max(0, ...ys)
  const ys1 = step(high - low || 1, 4), yMin = Math.floor(low / ys1) * ys1, yMax = Math.max(Math.ceil(high / ys1) * ys1, yMin + ys1)

  const small = attrs(12, MUTED), label = attrs(13, INK, true)
  if (lines.length > 1) {
    let x = 32
    lines.forEach((l, i) => {
      const name = fit(l.name || 'Line ' + (i + 1), attrs(13, INK), 170)
      line(x, top + 9, x + 16, top + 9, SERIES[i], 3)
      text(name, x + 22, top, attrs(13, INK))
      x += 22 + width(name, attrs(13, INK)) + 20
    })
    top += 28
  }
  const ticks = []
  for (let v = yMin; v <= yMax + ys1 / 2; v += ys1) ticks.push(v)
  const left = 40 + Math.max(...ticks.map(v => width(number(v) + unit, small))), right = W - 84, bottom = H - 48
  const X = v => left + ((v - x0) / (x1 - x0)) * (right - left), Y = v => bottom - ((v - yMin) / (yMax - yMin)) * (bottom - top - 8)
  ticks.forEach(v => {
    line(left, Y(v), right, Y(v), GRID, 1)
    text(number(v) + unit, left - 8, Y(v) - 8, small, 1)
  })
  const xs = timed ? timeTicks(x0, x1) : [0, 1, 2, 3, 4].map(i => x0 + ((x1 - x0) * i) / 4)
  xs.forEach(v => {
    const d = new Date(v)
    const day = d.getDate() + ' ' + MONTHS[d.getMonth()], clock = pad(d.getHours()) + ':' + pad(d.getMinutes())
    const s = !timed ? number(v) : x1 - x0 > 4 * 864e5 ? day : x1 - x0 > 864e5 ? day + ' ' + clock : clock
    text(s, X(v), bottom + 8, small, 0.5)
  })
  if (limit) line(left, Y(limit.value), right, Y(limit.value), MUTED, 1.5, true)
  const used = []
  lines.forEach((l, i) => {
    const p = $.NSBezierPath.bezierPath
    let open = false
    l.pts.forEach(([x, y]) => {
      if (y === null) { open = false; return }
      const at = $.NSMakePoint(X(x), H - Y(y))
      if (open) p.lineToPoint(at)
      else p.moveToPoint(at)
      open = true
    })
    p.lineWidth = 2
    p.lineJoinStyle = 1
    p.lineCapStyle = 1
    color(SERIES[i]).setStroke
    p.stroke
    const [ex, ey] = l.pts.filter(q => q[1] !== null).pop()
    dot(X(ex), Y(ey), 6, SURFACE)
    dot(X(ex), Y(ey), 4, SERIES[i])
    // a value that would sit on another one is left to the axis
    if (used.every(u => Math.abs(u - Y(ey)) > 16)) {
      used.push(Y(ey))
      text(fit(number(ey) + unit, label, 72), X(ex) + 10, Y(ey) - 9, label)
    }
  })
  if (limit) {
    const s = fit(String(limit.name || 'Limit') + ' ' + number(limit.value) + unit, small, right - left - 20)
    color(SURFACE, 0.9).setFill
    $.NSBezierPath.bezierPathWithRect($.NSMakeRect(left + 2, H - Y(limit.value) + 3, width(s, small) + 8, 16)).fill
    text(s, left + 6, Y(limit.value) - 19, small)
  }
}

function drawBars(c, top, unit) {
  const bars = c.bars
  if (!Array.isArray(bars) || !bars.length || bars.length > 10) throw Error('bars must hold 1 to 10 [label, number] pairs')
  if (bars.some(b => !Array.isArray(b) || !isNum(b[1]) || b[1] < 0)) throw Error('bar values must be numbers of 0 or more')
  const name = attrs(13, INK), value = attrs(13, INK, true)
  const names = bars.map(b => fit(String(b[0]), name, 240))
  const left = 44 + Math.max(...names.map(n => width(n, name))), right = W - 110, max = Math.max(...bars.map(b => b[1])) || 1
  const row = Math.min(44, (H - 32 - top) / bars.length), thick = Math.min(24, row * 0.62)
  bars.forEach(([, v], i) => {
    const mid = top + row * (i + 0.5), len = (v / max) * (right - left)
    text(names[i], left - 12, mid - 9, name, 1)
    if (len > 0) {
      color(SERIES[0]).setFill
      const r = Math.min(4, len / 2)
      $.NSBezierPath.bezierPathWithRoundedRectXRadiusYRadius($.NSMakeRect(left, H - mid - thick / 2, len, thick), r, r).fill
      $.NSBezierPath.bezierPathWithRect($.NSMakeRect(left, H - mid - thick / 2, len / 2, thick)).fill
    }
    text(number(v) + unit, left + len + 8, mid - 9, value)
  })
  line(left, top, left, top + row * bars.length, '#bdbdbd', 1)
}

function run(argv) {
  const raw = $.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null)
  const c = JSON.parse(ObjC.unwrap(raw))
  if (!c.title) throw Error('title is missing')
  if (Array.isArray(c.bars)) H = Math.min(450, (c.subtitle ? 80 : 58) + 44 * c.bars.length + 32)
  const rep = $.NSBitmapImageRep.alloc.initWithBitmapDataPlanesPixelsWidePixelsHighBitsPerSampleSamplesPerPixelHasAlphaIsPlanarColorSpaceNameBytesPerRowBitsPerPixel(
    null, W * SCALE, H * SCALE, 8, 4, true, false, $.NSCalibratedRGBColorSpace, 0, 0)
  rep.size = $.NSMakeSize(W, H)
  $.NSGraphicsContext.saveGraphicsState
  $.NSGraphicsContext.setCurrentContext($.NSGraphicsContext.graphicsContextWithBitmapImageRep(rep))
  color(SURFACE).setFill
  $.NSBezierPath.bezierPathWithRect($.NSMakeRect(0, 0, W, H)).fill
  text(fit(String(c.title), attrs(20, INK, true), W - 64), 32, 22, attrs(20, INK, true))
  let top = 58
  if (c.subtitle) {
    text(fit(String(c.subtitle), attrs(13, MUTED), W - 64), 32, 50, attrs(13, MUTED))
    top = 80
  }
  const unit = c.unit ? (/^[%a-zµ]{1,3}$/i.test(c.unit) ? c.unit : ' ' + c.unit) : ''
  if (c.bars) drawBars(c, top, unit)
  else drawLines(c, top, unit)
  $.NSGraphicsContext.restoreGraphicsState
  const png = rep.representationUsingTypeProperties(4, $.NSDictionary.dictionary)
  if (!png.writeToFileAtomically(argv[1], true)) throw Error('could not write the image')
}
