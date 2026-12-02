package wasmkit

import (
	"runtime"
	"unsafe"
)

const SizeContent int32 = 0x3FFFFFFF

func Pct(x int32) int32 {
	if x < 0 {
		if x < -268435455 {
			x = -268435455
		}
		return 0x20000000 | (268435455 - x)
	}
	if x > 268435455 {
		x = 268435455
	}
	return 0x20000000 | x
}

const (
	AlignDefault     int32 = 0
	AlignTopLeft     int32 = 1
	AlignTopMid      int32 = 2
	AlignTopRight    int32 = 3
	AlignBottomLeft  int32 = 4
	AlignBottomMid   int32 = 5
	AlignBottomRight int32 = 6
	AlignLeftMid     int32 = 7
	AlignRightMid    int32 = 8
	AlignCenter      int32 = 9
)

const (
	FlexFlowRow           int32 = 0x00
	FlexFlowColumn        int32 = 0x01
	FlexFlowRowWrap       int32 = 0x04
	FlexFlowColumnWrap    int32 = 0x05
)

const (
	FlexAlignStart        int32 = 0
	FlexAlignEnd          int32 = 1
	FlexAlignCenter       int32 = 2
	FlexAlignSpaceEvenly  int32 = 3
	FlexAlignSpaceAround  int32 = 4
	FlexAlignSpaceBetween int32 = 5
)

const (
	EventAll          int32 = 0
	EventPressed      int32 = 1
	EventShortClicked int32 = 4
	EventLongPressed  int32 = 5
	EventClicked      int32 = 7
	EventReleased     int32 = 8
	EventValueChanged int32 = 29
)

const (
	PartMain      int32 = 0x000000
	PartIndicator int32 = 0x020000
	PartKnob      int32 = 0x030000
)

const (
	FlagHidden     int32 = 1 << 0
	FlagClickable  int32 = 1 << 1
	FlagScrollable int32 = 1 << 4
)

const (
	FontDefault      int32 = 0
	FontMontserrat12 int32 = 12
	FontMontserrat14 int32 = 14
	FontMontserrat16 int32 = 16
	FontMontserrat20 int32 = 20
	FontMontserrat24 int32 = 24
	FontMontserrat28 int32 = 28
	FontMontserrat32 int32 = 32
	FontSimSun14Cjk  int32 = 1014
	FontSimSun16Cjk  int32 = 1016
)

const (
	PropWidth         int32 = 1
	PropHeight        int32 = 2
	PropX             int32 = 3
	PropY             int32 = 4
	PropPadTop        int32 = 5
	PropPadBottom     int32 = 6
	PropPadLeft       int32 = 7
	PropPadRight      int32 = 8
	PropPadRow        int32 = 9
	PropPadColumn     int32 = 10
	PropPadAll        int32 = 11
	PropRadius        int32 = 12
	PropOpa           int32 = 13
	PropBgColor       int32 = 20
	PropBgOpa         int32 = 21
	PropBorderColor   int32 = 24
	PropBorderWidth   int32 = 25
	PropBorderOpa     int32 = 26
	PropTextColor     int32 = 40
	PropTextOpa       int32 = 41
	PropTextAlign     int32 = 42
	PropTextFontId    int32 = 45
	PropArcWidth      int32 = 50
	PropArcColor      int32 = 51
	PropArcOpa        int32 = 52
	PropArcRounded    int32 = 53
)

//go:wasmimport esp_sys log
func hostSysLog(level int32, ptr unsafe.Pointer, len int32) int32

//go:wasmimport esp_sys uptime_us
func hostSysUptimeUs() int64

//go:wasmimport esp_lvgl screen_active
func ScreenActive() int32

//go:wasmimport esp_lvgl obj_clean
func ObjClean(obj int32) int32

//go:wasmimport esp_lvgl timer_create
func TimerCreate(periodMs int32, cbID int32) int32

//go:wasmimport esp_lvgl timer_delete
func TimerDelete(timer int32) int32

//go:wasmimport esp_lvgl obj_create
func ObjCreate(parent int32) int32

//go:wasmimport esp_lvgl obj_set_pos
func ObjSetPos(obj, x, y int32) int32

//go:wasmimport esp_lvgl obj_set_size
func ObjSetSize(obj, w, h int32) int32

//go:wasmimport esp_lvgl obj_align
func ObjAlign(obj, align, x, y int32) int32

//go:wasmimport esp_lvgl obj_add_flag
func ObjAddFlag(obj, flag int32) int32

//go:wasmimport esp_lvgl obj_remove_flag
func ObjRemoveFlag(obj, flag int32) int32

//go:wasmimport esp_lvgl obj_set_flex_flow
func ObjSetFlexFlow(obj, flow int32) int32

//go:wasmimport esp_lvgl obj_set_flex_align
func ObjSetFlexAlign(obj, mainAlign, crossAlign, trackAlign int32) int32

//go:wasmimport esp_lvgl obj_set_flex_grow
func ObjSetFlexGrow(obj, grow int32) int32

//go:wasmimport esp_lvgl obj_add_event
func ObjAddEvent(obj, code, cbID int32) int32

//go:wasmimport esp_lvgl obj_set_style_i32
func ObjSetStyle(obj, prop, val, selector int32) int32

//go:wasmimport esp_lvgl label_create
func LabelCreate(parent int32) int32

//go:wasmimport esp_lvgl label_set_text
func hostLabelSetText(obj int32, ptr unsafe.Pointer, len int32) int32

//go:wasmimport esp_lvgl label_set_long_mode
func LabelSetLongMode(obj, mode int32) int32

//go:wasmimport esp_lvgl btn_create
func BtnCreate(parent int32) int32

//go:wasmimport esp_lvgl bar_create
func BarCreate(parent int32) int32

//go:wasmimport esp_lvgl bar_set_range
func BarSetRange(obj, minV, maxV int32) int32

//go:wasmimport esp_lvgl bar_set_value
func BarSetValue(obj, val, anim int32) int32

//go:wasmimport esp_lvgl arc_create
func ArcCreate(parent int32) int32

//go:wasmimport esp_lvgl arc_set_range
func ArcSetRange(obj, minV, maxV int32) int32

//go:wasmimport esp_lvgl arc_set_value
func ArcSetValue(obj, val int32) int32

//go:wasmimport esp_lvgl arc_set_angles
func ArcSetAngles(obj, startDeg, endDeg, bgEndDeg int32) int32

//go:wasmimport esp_lvgl led_create
func LedCreate(parent int32) int32

//go:wasmimport esp_lvgl led_set
func LedSet(obj, rgb, brightness int32) int32

func SysLog(msg string) {
	if msg == "" {
		return
	}
	hostSysLog(1, unsafe.Pointer(unsafe.StringData(msg)), int32(len(msg)))
	runtime.KeepAlive(msg)
}

func UptimeUs() int64 {
	return hostSysUptimeUs()
}

func LabelSetText(obj int32, text string) int32 {
	var p unsafe.Pointer
	if len(text) > 0 {
		p = unsafe.Pointer(unsafe.StringData(text))
	}
	res := hostLabelSetText(obj, p, int32(len(text)))
	runtime.KeepAlive(text)
	return res
}
