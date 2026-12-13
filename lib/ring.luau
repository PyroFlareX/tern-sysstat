-- SVG ring gauges. Tern draws them as images (an `image` node over a block), because CSS
-- conic-gradient and inline <svg> element nodes do not render in plugin views.
local M = {}

local SIZE = 64
local THICK = 6
local RADIUS = (SIZE - THICK) / 2
local CIRC = 2 * math.pi * RADIUS

--- A ring filled to `pct` (0-100) in `color`, over a translucent track that suits light and dark themes.
--- It starts at 12 o'clock and runs clockwise.
function M.svg(pct, color)
	pct = math.max(0, math.min(100, pct))
	local c = SIZE / 2
	local fill = ""
	if pct > 0 then
		fill = string.format(
			'<circle cx="%d" cy="%d" r="%g" fill="none" stroke="%s" stroke-width="%d" stroke-linecap="round"'
				.. ' stroke-dasharray="%.2f %.2f" transform="rotate(-90 %d %d)"/>',
			c, c, RADIUS, color, THICK, CIRC * pct / 100, CIRC, c, c
		)
	end
	return string.format(
		'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" width="%d" height="%d">'
			.. '<circle cx="%d" cy="%d" r="%g" fill="none" stroke="#808080" stroke-opacity="0.25" stroke-width="%d"/>%s</svg>',
		SIZE, SIZE, SIZE, SIZE, c, c, RADIUS, THICK, fill
	)
end

M.SIZE = SIZE

return M
