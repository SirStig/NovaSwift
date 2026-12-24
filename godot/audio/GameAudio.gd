# Sound frontend only: what plays and the 16-voice rules are shared Swift (SoundCues, SoundVoiceBoard). Do not reimplement mixing here.
extends Node

const Prefs = preload("res://Prefs.gd")

var _nova: Object
var _players: Array[AudioStreamPlayer] = []
var _streams := {}            # snd id -> AudioStreamWAV, or null for "no such sound"
var _stride := 6

var master_volume := 1.0
var sfx_volume := 1.0
var ui_volume := 1.0
var muted := false
## No ambience over menus, though the world still reports "landed".
var menu_probe: Callable = Callable()

var _ambient: AudioStreamPlayer
var _ambient_id := -1
var _was_landed := false

# quickHyperjump: snd 128 looped until the jump commits.
var _charge: AudioStreamPlayer
var _charge_id: int = -1

var cues_started := 0
var missing_sounds: Dictionary = {}


func setup(nova: Object) -> void:
	_nova = nova
	_stride = int(nova.sound_stride())
	for i in int(nova.sound_voice_count()):
		var p := AudioStreamPlayer.new()
		p.name = "Voice%d" % i
		add_child(p)
		_players.append(p)
	_ambient = AudioStreamPlayer.new()
	_ambient.name = "Ambient"
	add_child(_ambient)
	_charge = AudioStreamPlayer.new()
	_charge.name = "HyperspaceCharge"
	add_child(_charge)


func _process(_delta: float) -> void:
	if _nova != null:
		apply(_nova.drain_sound_cues())
		_track_ambient()
		_track_charge()
		if _ambient != null and _ambient.playing:
			_ambient.volume_db = _db(1.0, false)   # follows the Settings sliders live


func _track_ambient() -> void:
	var landed: bool = _nova.is_landed()
	if menu_probe.is_valid() and bool(menu_probe.call()):
		landed = false
	if landed == _was_landed:
		return
	_was_landed = landed
	if not landed:
		stop_ambient()
	elif _nova.has_method("landed_ambient_sound"):
		start_ambient(int(_nova.landed_ambient_sound()))


## CustSndID loop; level = master x effects.
func start_ambient(sound_id: int) -> void:
	if _ambient == null:
		return
	# CustSndID only when >= 128 and "Ambient Sounds" is on (0x00491f30).
	if not bool(Prefs.get_value("classic", "ambient_sounds")) or muted or sound_id < 128:
		stop_ambient()
		return
	var base: AudioStreamWAV = stream_for(sound_id)
	if base == null:
		stop_ambient()
		return
	var loop: AudioStreamWAV = base.duplicate() as AudioStreamWAV
	loop.loop_mode = AudioStreamWAV.LOOP_FORWARD
	loop.loop_begin = 0
	loop.loop_end = int(float(base.data.size()) / (4.0 if base.stereo else 2.0))
	_ambient_id = sound_id
	_ambient.stream = loop
	_ambient.pitch_scale = 1.0
	_ambient.volume_db = _db(1.0, false)
	_ambient.play()


func stop_ambient() -> void:
	_ambient_id = -1
	if _ambient != null:
		_ambient.stop()


func _track_charge() -> void:
	if _charge == null or not _nova.has_method("hyperspace_charge_loop_sound"):
		return
	var want: int = int(_nova.hyperspace_charge_loop_sound())
	if muted:
		want = -1
	if want == _charge_id:
		if _charge.playing:
			_charge.volume_db = _db(1.0, false)   # follows the Settings sliders live
		return
	if want < 0:
		stop_charge()
		return
	var base: AudioStreamWAV = stream_for(want)
	if base == null:
		stop_charge()
		return
	var loop: AudioStreamWAV = base.duplicate() as AudioStreamWAV
	loop.loop_mode = AudioStreamWAV.LOOP_FORWARD
	loop.loop_begin = 0
	loop.loop_end = int(float(base.data.size()) / (4.0 if base.stereo else 2.0))
	_charge_id = want
	_charge.stream = loop
	_charge.pitch_scale = 1.0
	_charge.volume_db = _db(1.0, false)
	_charge.play()


func stop_charge() -> void:
	_charge_id = -1
	if _charge != null:
		_charge.stop()


func charge_playing() -> bool:
	return _charge != null and _charge.playing


func ambient_playing() -> bool:
	return _ambient != null and _ambient.playing


func stop_all() -> void:
	stop_ambient()
	stop_charge()
	_was_landed = false
	if _nova != null and _nova.has_method("sound_stop"):
		_nova.sound_stop(0)


func apply(rows: PackedFloat32Array) -> void:
	var i := 0
	while i + _stride <= rows.size():
		var node := int(rows[i])
		var sound_id := int(rows[i + 1])
		var gain := rows[i + 2]
		var action := int(rows[i + 3])
		var rate := rows[i + 4]
		var is_ui := rows[i + 5] > 0.5
		i += _stride
		if node < 0 or node >= _players.size():
			continue
		var p := _players[node]
		match action:
			2:
				p.stop()
			1:
				var stream := stream_for(sound_id)
				if stream == null:
					continue
				p.stream = stream
				p.pitch_scale = maxf(rate, 0.01)
				p.volume_db = _db(gain, is_ui)
				p.play()
				cues_started += 1
			_:
				p.volume_db = _db(gain, is_ui)


func _db(gain: float, is_ui: bool) -> float:
	var level := gain * master_volume * sfx_volume * (ui_volume if is_ui else 1.0)
	if muted or level <= 0.0:
		return -80.0
	return linear_to_db(level)


func stream_for(sound_id: int) -> AudioStreamWAV:
	if _streams.has(sound_id):
		return _streams[sound_id]
	var stream: AudioStreamWAV = null
	var info: PackedInt32Array = _nova.sound_info(sound_id)
	if info.size() >= 4 and info[3] > 0:
		stream = AudioStreamWAV.new()
		stream.format = AudioStreamWAV.FORMAT_16_BITS   # info[2] is always 16
		stream.stereo = info[1] == 2
		stream.mix_rate = info[0]
		stream.data = _nova.sound_pcm(sound_id)
	_streams[sound_id] = stream
	if stream == null:
		missing_sounds[sound_id] = true
	return stream


## n 1-5 = snd 150-154.
func beep(n: int) -> void:
	_nova.sound_beep(n)
