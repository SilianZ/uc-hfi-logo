"use client"

import { useEffect, useRef, useState } from "react"
import type { PointerEvent } from "react"

import { Toggle } from "@/components/ui/toggle"
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group"

import type { Light } from "./hfi-renderer"

const modes = [
  { name: "Default", side: -1 },
  { name: "Top", side: 0 },
  { name: "Right", side: 1 },
  { name: "Bottom", side: 2 },
  { name: "Left", side: 3 },
] as const

const initialMode = modes[0]

export function HfiStudio() {
  const [mode, setMode] = useState<(typeof modes)[number]>(initialMode)
  const [color, setColor] = useState(false)
  const [unavailable, setUnavailable] = useState(false)
  const canvasRef = useRef<HTMLCanvasElement>(null)
  const requestFrame = useRef<() => void>(null)
  const light = useRef<Light>({
    side: initialMode.side,
    hovering: false,
    pointerX: 0,
    pointerY: 0,
    chromatic: false,
  })

  useEffect(() => {
    const canvas = canvasRef.current
    if (!canvas) return

    let mounted = true
    let dispose: (() => void) | undefined
    function showFailure(error: unknown) {
      if (!mounted) return
      console.warn("HFI renderer unavailable", error)
      setUnavailable(true)
    }

    void import("./hfi-renderer")
      .then(({ mountHfiScene }) => {
        if (!mounted) return
        const scene = mountHfiScene(canvas, () => light.current, showFailure)
        requestFrame.current = scene.requestFrame
        dispose = scene.dispose
      })
      .catch(showFailure)

    return () => {
      mounted = false
      requestFrame.current = null
      dispose?.()
    }
  }, [])

  function clearBrush() {
    light.current.hovering = false
    requestFrame.current?.()
  }

  function followPointer(event: PointerEvent<HTMLButtonElement>) {
    if (!event.isPrimary || event.pointerType !== "mouse") return
    const stage = event.currentTarget.getBoundingClientRect()
    if (!stage.width || !stage.height) return
    light.current.hovering = true
    light.current.pointerX = (event.clientX - stage.left) / stage.width
    light.current.pointerY = (event.clientY - stage.top) / stage.height
    requestFrame.current?.()
  }

  function changeMode(values: readonly string[]) {
    const next = modes.find(({ name }) => name === values[0])
    if (!next) return
    setMode(next)
    light.current.side = next.side
    clearBrush()
  }

  function changeColor(next: boolean) {
    light.current.chromatic = next
    setColor(next)
    requestFrame.current?.()
  }

  return (
    <main className="dark relative isolate min-h-svh overflow-hidden bg-black text-foreground scheme-dark">
      <h1 className="sr-only">HFI</h1>
      <button
        type="button"
        aria-label="Toggle RGB on the HFI logo"
        aria-pressed={color}
        disabled={unavailable}
        className="absolute inset-0 size-full cursor-pointer outline-none focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-ring"
        onClick={() => changeColor(!light.current.chromatic)}
        onPointerEnter={followPointer}
        onPointerMove={followPointer}
        onPointerLeave={clearBrush}
        onPointerCancel={clearBrush}
      >
        <canvas
          ref={canvasRef}
          className="pointer-events-none invisible block size-full data-ready:visible"
          aria-hidden="true"
        />
      </button>
      {unavailable ? (
        <p role="status" className="absolute inset-0 grid place-items-center text-sm text-muted-foreground">
          WebGPU rendering unavailable.
        </p>
      ) : (
        <div className="absolute top-4 right-4 flex max-w-[calc(100%-2rem)] flex-wrap justify-end gap-1 rounded-lg border border-border bg-card p-1">
          <ToggleGroup
            aria-label="Lit edges"
            size="sm"
            spacing={1}
            value={[mode.name]}
            onValueChange={changeMode}
          >
            {modes.map(({ name }) => (
              <ToggleGroupItem key={name} value={name} className="cursor-pointer">
                {name}
              </ToggleGroupItem>
            ))}
          </ToggleGroup>
          <Toggle size="sm" variant="outline" aria-label="RGB lighting" pressed={color} onPressedChange={changeColor}>
            RGB
          </Toggle>
        </div>
      )}
    </main>
  )
}
