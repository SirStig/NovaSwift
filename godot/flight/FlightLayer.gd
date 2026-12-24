# A CanvasItem has one blend mode, so the renderer stacks these. "fill" draws flat colour x texture alpha (Apple's colorBlendFactor).
extends Node2D

const FILL_SHADER := """
shader_type canvas_item;
varying vec4 tint;
void vertex() { tint = COLOR; }
void fragment() { COLOR = vec4(tint.rgb, tint.a * texture(TEXTURE, UV).a); }
"""

var draw_fn: Callable
var mode := "mix"


func setup(blend: String, fn: Callable) -> void:
	mode = blend
	draw_fn = fn
	match blend:
		"add":
			var m := CanvasItemMaterial.new()
			m.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
			material = m
		"fill":
			var sh := Shader.new()
			sh.code = FILL_SHADER
			var sm := ShaderMaterial.new()
			sm.shader = sh
			material = sm


func _draw() -> void:
	if draw_fn.is_valid():
		draw_fn.call(self)
