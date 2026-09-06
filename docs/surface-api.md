# Surface capabilities

Renderer integrations may call `require('volt-picker').surface_info(handle)`
instead of traversing the private View.ui table. It returns nil for a retired
surface, otherwise a copied descriptor: input_window, windows, zindex, envelope.
The window capabilities are for renderer/cursor integration, not user mappings.
The envelope includes row/col/width/height when layout is measured.

`raise_surface(handle, floor)` promotes the owned float group, preserving internal
stacking order. It returns whether any window changed. A nil handle targets the
active surface; stale non-nil handles do not borrow another session.

Readiness remains `is_render_ready(handle)`; liveness is `is_alive(handle)`,
and cancellation is `destroy(handle, reason)`. A created window is not proof of
render readiness. Test: `tests/surface_api.lua`.
