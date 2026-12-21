# #1327 — persistent shell clearance for the existing Back overlay

## Accepted correction

The existing OnboardingView remains the sole Back owner. A shell reserving Back space must keep its visible scroll viewport below that actual padded overlay, independently of optional eyebrow/header content and after scrolling at 200% text. This is a layout correction, not a journey, account, permission, consent, service, controller, native or system-UI change.

## Why the reservation belongs outside the scroll

Previously the single-scroll branch put the reservation inside the optional top strip. Headerless steps received none, and even a present strip scrolled away, allowing interactive content beneath the fixed Back overlay. A fixed outer inset gives the scroll its own clipped paint/hit-test region below Back; the top strip now owns only its optional content. Normal bounded stacked/split layout and directional trailing action placement retain their existing owners.

## Compressed and unbounded constraints

Single-scroll reservation is the smaller of the scaled band and the larger of the existing unscaled 56 px band or half the usable height. The parent explicitly approved the 56 px floor after reviewing a half-height-only draft: shrinking below that floor could reintroduce underlay. The full scaled band is used when room permits, opt-out pays none, and ordinary padding avoids Expanded under unbounded constraints.

The tests measure the production Back widget's actual outer padding, not a fake overlay or assumed inner button size. A 200% / 112 px usable IME viewport retains clearance, a hittable action and one Back transition. At 80 px usable height, the remaining scroll viewport cannot display a full 48 px action; it still cannot paint or hit-test under Back. No general underlay waiver or guarantee of fully exposed touch targets at physically insufficient heights is introduced. Unbounded-parent coverage is layout compatibility, not a promise to pin this shell against an arbitrary ancestor-owned scroll.

## Verification boundary

New tests mount real OnboardingView and a real controller with two eligible visited steps, cover headerless/header-only/eyebrow-only layouts, a genuinely scrolled interactive/semantic target at 200%, short/IME constraints, opt-out, unbounded layout and LTR/RTL trailing actions. One original-layout mutant must fail both specific headerless and scrolled-overlap checks while adjacent opt-out/footer controls remain valid; all phases are dry-run before capture. Existing positive controls and fallback goldens are retained. The completed virtual-time correction and every other production file remain unchanged. Parent alone owns any authorized private device verification; unperformed hardware is not claimed.
