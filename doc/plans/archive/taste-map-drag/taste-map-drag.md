# Taste map drag ("Rising edges")

## Problem

The taste map on the shot summary only accepted taps. A sideways drag on it was
taken by the page view and flipped to the Chart page.

## Design

- The map claims every touch as soon as it lands, so a drag never turns the page.
- The two edges a taste leans toward rise as coloured swells that peak beside the
  finger. The taste is spelled out in large words on the opposite side, clear of
  the hand.
- The taste is saved once, when the finger lifts. An interrupted touch restores
  the previous taste.
- A tap still places the marker, a tap on an edge word still sets 0.75 toward that
  edge, and a tap on the marker still clears the taste.
- `TastePoint` rounds to 0.01, about 2 logical pixels on the map. The drag uses
  unrounded positions and rounds only when it saves.

## Drawing on the P80X

The target tablet has a PowerVR GE8322 and renders with Skia on OpenGL ES.

- `TasteMotion` drives the painter and the marker through `repaint`. A move does
  not rebuild or lay out any widget. The status line rebuilds only when its
  wording changes.
- Both swells are one `drawVertices` call with a fixed vertex count. Transparent
  outer vertices smooth the edges, and the mesh follows the rounded corners, so
  there is no clip, path or offscreen layer.
- Words are laid out once per size, colour and opacity step, then reused.
- The map surface is a separate layer. The panel backdrop gradient is in the
  backdrop's own layer, so other repaints do not redraw it.
- The ticker stops when the motion settles. A resting map draws no frames.
