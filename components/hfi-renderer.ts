import { compute, effect, frame, init, storage, surface, target, texture } from "vgpu"
import type { Compute, Effect, Gpu, Surface, Target } from "vgpu"
import { createSampler } from "vgpu/core"

import emitterShader from "./hfi-emitters.wgsl"
import compositeShader from "./hfi-logo.wgsl"
import radianceShader from "./hfi-radiance.wgsl"

export type Light = {
  side: -1 | 0 | 1 | 2 | 3
  hovering: boolean
  pointerX: number
  pointerY: number
  chromatic: boolean
}

// Time to traverse 90% of a step: hover attack, hover release, edge mode, RGB.
const RESPONSE_SECONDS = [0.65, 2.4, 0.75, 0.55] as const
const RATE_AT_90_PERCENT = 3.88972
// After this many response intervals the remaining error is below 0.01%.
const SETTLE_INTERVALS = 3.1
// The poster finishes fading at 620 ms (globals.css); leave one short black beat before ignition.
const IGNITION_START_MS = 720
const INTRO_HOLD_MS = IGNITION_START_MS + 2000
const INTRO_FADE_MS = 3000

interface Lighting {
  pointerUV: number[]
  hovering: number
  side: number
  chroma: number
  time: number
  introGlow: number
  ignitionAgeMs: number
  decay: number[]
  carry: number[]
}

interface HfiScene {
  screen: Surface
  radiance: Target
  emit: Compute
  trace: Effect
  composite: Effect
  camera: { view: { aspect: number; markWidth: number; pixelWidth: number; dpr: number } }
  lights: { lighting: Lighting }
}

function createScene(gpu: Gpu, canvas: HTMLCanvasElement): HfiScene {
  const screen = surface(gpu, canvas, { size: [1, 1] })
  // 32 LED slots × 24 edges (six rectangles, four sides each).
  const emitters = texture(gpu, {
    kind: "2d", size: [32, 24], format: "rgba16float",
    usage: ["storage_binding", "texture_binding"], label: "HFI LED atlas",
  })
  // Five (driver, display) pairs per atlas cell; each invocation owns its cell.
  const history = storage(gpu, 32 * 24 * 5 * 2 * Float32Array.BYTES_PER_ELEMENT)
  const radiance = target(gpu, { size: [1, 1], format: "rgba16float", label: "HFI edge radiance" })
  const linearSampler = createSampler(gpu.device, { filter: "linear", wrap: "clamp" })
  const camera = { view: { aspect: 1, markWidth: 1, pixelWidth: 1, dpr: 1 } }
  const lights = { lighting: {
    pointerUV: [0, 0], hovering: 0, side: -1, chroma: 1, time: 0, introGlow: 1, ignitionAgeMs: 0,
    decay: [0, 0, 0, 0], carry: [0, 0, 0, 0],
  } }
  const emit = compute(gpu, emitterShader, {
    label: "HFI LED transitions", set: { ...lights, ...camera, history, emitters },
  })
  const trace = effect(gpu, radianceShader, {
    label: "HFI first-hit radiance",
    set: { ...camera, emitters },
  })
  const composite = effect(gpu, compositeShader, {
    label: "HFI floor and silhouette",
    set: { ...camera, emitters, radiance, linear_sampler: linearSampler },
  })
  return { screen, radiance, emit, trace, composite, camera, lights }
}

export function mountHfiScene(
  canvas: HTMLCanvasElement,
  readLight: () => Light,
  onFailure: (error: unknown) => void
) {
  let gpu: Gpu | undefined
  let scene: HfiScene | undefined
  let pending = 0
  let disposed = false
  let ready = false
  let needsResize = true
  let lastDpr = 0
  let lastTick: number | undefined
  let settling = 0
  let introStart: number | undefined
  let introOwnsTint = true
  const motion = window.matchMedia("(prefers-reduced-motion: reduce)")
  let densityQuery = window.matchMedia(`(resolution: ${window.devicePixelRatio}dppx)`)
  const observer = new ResizeObserver(invalidateSize)

  function invalidateSize() {
    needsResize = true
    requestFrame()
  }

  function densityChanged() {
    densityQuery.removeEventListener("change", densityChanged)
    densityQuery = window.matchMedia(`(resolution: ${window.devicePixelRatio}dppx)`)
    densityQuery.addEventListener("change", densityChanged)
    invalidateSize()
  }

  function requestFrame() {
    if (ready && !disposed && !pending && !document.hidden) pending = requestAnimationFrame(render)
  }

  function visibilityChanged() {
    lastTick = undefined
    if (document.hidden) {
      cancelAnimationFrame(pending)
      pending = 0
    } else requestFrame()
  }

  function render(now: number) {
    pending = 0
    if (!gpu || !scene) return
    const { screen, radiance, emit, trace, composite, camera, lights } = scene
    const { view } = camera
    const { lighting } = lights

    try {
      const dpr = window.devicePixelRatio
      if (needsResize || dpr !== lastDpr) {
        const width = canvas.clientWidth
        const height = canvas.clientHeight
        if (!width || !height) return
        lastDpr = dpr
        const scale = Math.min(dpr, gpu.device.limits.maxTextureDimension2D / Math.max(width, height))
        const targetWidth = Math.max(1, Math.round(width * scale))
        const targetHeight = Math.max(1, Math.round(height * scale))
        screen.resize([targetWidth, targetHeight])
        // Only the diffuse floor uses this buffer. Contact light is traced on the surface.
        const floorScale = Math.min(scale, 0.5)
        radiance.resize([Math.ceil(width * floorScale), Math.ceil(height * floorScale)])
        view.aspect = width / height
        view.markWidth = Math.min(0.55, view.aspect * 0.58)
        view.dpr = targetHeight / height
        view.pixelWidth = 1 / (targetHeight * view.markWidth)
        emit.set(camera)
        trace.set(camera)
        composite.set(camera)
        if (lighting.hovering) settling = RESPONSE_SECONDS[1] * SETTLE_INTERVALS
        needsResize = false
      }

      const { side, hovering, pointerX, pointerY, chromatic } = readLight()
      const dt = lastTick === undefined ? 0 : Math.max(0, (now - lastTick) / 1000)
      lastTick = now
      settling = Math.max(0, settling - dt)
      if (lighting.introGlow > 0) {
        introStart ??= now
        const elapsed = now - introStart
        const t = Math.min(1, Math.max(0, (elapsed - INTRO_HOLD_MS) / INTRO_FADE_MS))
        lighting.introGlow = motion.matches ? 0 : (1 - t) * (1 - t) * (1 + 2 * t)
        if (chromatic) introOwnsTint = false

        lighting.ignitionAgeMs = elapsed - IGNITION_START_MS
      }
      const chroma = chromatic ? 1 : introOwnsTint ? lighting.introGlow : 0
      // Let the GPU finish a stationary pointer's release without a readback.
      if (Number(hovering) !== lighting.hovering ||
          (hovering && (pointerX !== lighting.pointerUV[0] || pointerY !== lighting.pointerUV[1]))) {
        settling = RESPONSE_SECONDS[1] * SETTLE_INTERVALS
      }
      if (side !== lighting.side) settling = Math.max(settling, RESPONSE_SECONDS[2] * SETTLE_INTERVALS)
      if (chroma !== lighting.chroma) settling = Math.max(settling, RESPONSE_SECONDS[3] * SETTLE_INTERVALS)
      if (motion.matches) settling = 0

      lighting.pointerUV[0] = pointerX
      lighting.pointerUV[1] = pointerY
      lighting.hovering = Number(hovering)
      lighting.side = side
      lighting.chroma = chroma
      for (let i = 0; i < RESPONSE_SECONDS.length; i++) {
        const step = dt * RATE_AT_90_PERCENT / RESPONSE_SECONDS[i]
        const decay = settling > 0 ? Math.exp(-step) : 0
        lighting.decay[i] = decay
        lighting.carry[i] = step * decay
      }
      // Resume the same travelling band when returning to Default; don't reset its phase.
      if (!motion.matches) lighting.time += Math.min(dt, 0.1)
      emit.set(lights)
      frame(gpu, (step) => {
        step.computePass((pass) => pass.dispatch(emit, 1, 24))
        step.pass(radiance, trace)
        step.pass(screen, composite)
      })
      if (canvas.dataset.ready === undefined) canvas.dataset.ready = ""
      if ((!motion.matches && side === -1) || lighting.introGlow > 0 || settling > 0) requestFrame()
      else lastTick = undefined
    } catch (error) {
      fail(error)
    }
  }

  function dispose() {
    if (disposed) return
    disposed = true
    observer.disconnect()
    densityQuery.removeEventListener("change", densityChanged)
    motion.removeEventListener("change", requestFrame)
    document.removeEventListener("visibilitychange", visibilityChanged)
    if (pending) cancelAnimationFrame(pending)
    delete canvas.dataset.ready
    scene?.composite.dispose()
    scene?.trace.dispose()
    scene?.emit.dispose()
    scene?.screen.dispose()
    gpu?.dispose()
  }

  function fail(error: unknown) {
    if (disposed) return
    dispose()
    onFailure(error)
  }

  void (async () => {
    gpu = await init({ powerPreference: "low-power" })
    if (disposed) {
      gpu.dispose()
      return
    }
    void gpu.lost.then(fail)
    scene = createScene(gpu, canvas)
    await Promise.all([
      scene.emit.compile(),
      scene.trace.compile(scene.radiance),
      scene.composite.compile(scene.screen),
    ])
    if (disposed) return
    ready = true
    densityQuery.addEventListener("change", densityChanged)
    motion.addEventListener("change", requestFrame)
    document.addEventListener("visibilitychange", visibilityChanged)
    observer.observe(canvas)
  })().catch(fail)

  return { dispose, requestFrame }
}
