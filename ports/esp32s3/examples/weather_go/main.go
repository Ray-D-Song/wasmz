package main

import (
	"math"
	"strconv"
	"strings"

	"github.com/ray-d-song/wasmz/wasmkit"
)

const (
	cbBoot    int32 = 1
	cbRefresh int32 = 2
)

type weatherUI struct {
	cityLbl    int32
	statusLed  int32
	statusLbl  int32
	tempLbl    int32
	condLbl    int32
	badgeBox   int32
	badgeArc   int32
	badgeGlyph int32
	humLbl     int32
	humBar     int32
	windLbl    int32
	feelLbl    int32
	footLbl    int32
	bootTimer  int32
	pollTimer  int32
	city       string
	lat        float64
	lon        float64
	hasGeo     bool
}

var ui *weatherUI

// Lightweight JSON helpers keep Go binary compact (~1.5 MB) for ESP32-S3 SPIFFS & PSRAM.
func jsonFindKey(s, key string) (string, bool) {
	needle := `"` + key + `":`
	idx := strings.Index(s, needle)
	if idx < 0 {
		return "", false
	}
	rest := strings.TrimSpace(s[idx+len(needle):])
	return rest, true
}

func jsonString(s, key string) (string, bool) {
	rest, ok := jsonFindKey(s, key)
	if !ok || len(rest) == 0 || rest[0] != '"' {
		return "", false
	}
	rest = rest[1:]
	end := strings.IndexByte(rest, '"')
	if end < 0 {
		return "", false
	}
	return rest[:end], true
}

func jsonFloat(s, key string) (float64, bool) {
	rest, ok := jsonFindKey(s, key)
	if !ok {
		return 0, false
	}
	end := 0
	for end < len(rest) {
		c := rest[end]
		if (c >= '0' && c <= '9') || c == '-' || c == '+' || c == '.' || c == 'e' || c == 'E' {
			end++
		} else {
			break
		}
	}
	if end == 0 {
		return 0, false
	}
	v, err := strconv.ParseFloat(rest[:end], 64)
	if err != nil {
		return 0, false
	}
	return v, true
}

func jsonSection(s, key string) string {
	rest, ok := jsonFindKey(s, key)
	if !ok {
		return s
	}
	return rest
}

func makeLightCard(parent, height, radius int32) int32 {
	c := wasmkit.ObjCreate(parent)
	wasmkit.ObjSetSize(c, wasmkit.Pct(100), height)
	wasmkit.ObjSetStyle(c, wasmkit.PropBgColor, 0xFFFFFF, wasmkit.PartMain)
	wasmkit.ObjSetStyle(c, wasmkit.PropBgOpa, 255, wasmkit.PartMain)
	wasmkit.ObjSetStyle(c, wasmkit.PropBorderColor, 0xDCE5F2, wasmkit.PartMain)
	wasmkit.ObjSetStyle(c, wasmkit.PropBorderWidth, 1, wasmkit.PartMain)
	wasmkit.ObjSetStyle(c, wasmkit.PropRadius, radius, wasmkit.PartMain)
	wasmkit.ObjSetStyle(c, wasmkit.PropPadAll, 8, wasmkit.PartMain)
	wasmkit.ObjRemoveFlag(c, wasmkit.FlagScrollable)
	return c
}

func describeWMO(code int) (desc string, glyph string, bgHex, accentHex int32, arcEnd int32) {
	switch {
	case code == 0:
		return "晴天", "SUN", 0xFEF3C7, 0xF59E0B, 360
	case code <= 2:
		return "晴天多雲", "FAIR", 0xFEF9C3, 0xEAB308, 280
	case code == 3:
		return "多雲", "CLD", 0xE2E8F0, 0x64748B, 220
	case code == 45 || code == 48:
		return "暗天", "FOG", 0xE2E8F0, 0x475569, 200
	case code >= 51 && code <= 67:
		return "小到中雨", "RAIN", 0xE0F2FE, 0x0284C7, 290
	case code >= 71 && code <= 77:
		return "降雪", "SNOW", 0xEFF6FF, 0x3B82F6, 260
	case code >= 80 && code <= 82:
		return "有雨", "SHWR", 0xE0F2FE, 0x0369A1, 310
	case code >= 95:
		return "大風雨", "STRM", 0xEDE9FE, 0x7C3AED, 340
	default:
		return "多雲", "CLDY", 0xE0F2FE, 0x0EA5E9, 240
	}
}

func buildLightUI() *weatherUI {
	scr := wasmkit.ScreenActive()
	wasmkit.ObjClean(scr)

	// Daylight Sky-White Canvas (#EFF4FA)
	wasmkit.ObjSetStyle(scr, wasmkit.PropBgColor, 0xEFF4FA, wasmkit.PartMain)
	wasmkit.ObjSetStyle(scr, wasmkit.PropBgOpa, 255, wasmkit.PartMain)
	wasmkit.ObjSetStyle(scr, wasmkit.PropPadAll, 7, wasmkit.PartMain)
	wasmkit.ObjSetStyle(scr, wasmkit.PropPadRow, 6, wasmkit.PartMain)
	wasmkit.ObjSetFlexFlow(scr, wasmkit.FlexFlowColumn)
	wasmkit.ObjSetFlexAlign(scr, wasmkit.FlexAlignSpaceBetween, wasmkit.FlexAlignCenter, wasmkit.FlexAlignCenter)
	wasmkit.ObjRemoveFlag(scr, wasmkit.FlagScrollable)

	// 1. Header Pill Card (City + Live Status)
	hdr := makeLightCard(scr, 32, 10)
	wasmkit.ObjSetStyle(hdr, wasmkit.PropPadLeft, 10, wasmkit.PartMain)
	wasmkit.ObjSetStyle(hdr, wasmkit.PropPadRight, 10, wasmkit.PartMain)

	cityLbl := wasmkit.LabelCreate(hdr)
	wasmkit.ObjSetStyle(cityLbl, wasmkit.PropTextFontId, wasmkit.FontSimSun16Cjk, wasmkit.PartMain)
	wasmkit.ObjSetStyle(cityLbl, wasmkit.PropTextColor, 0x0F172A, wasmkit.PartMain)
	wasmkit.LabelSetText(cityLbl, "实时天气")
	wasmkit.ObjAlign(cityLbl, wasmkit.AlignLeftMid, 0, 0)

	statusLed := wasmkit.LedCreate(hdr)
	wasmkit.ObjSetSize(statusLed, 9, 9)
	wasmkit.LedSet(statusLed, 0xF59E0B, 255)
	wasmkit.ObjAlign(statusLed, wasmkit.AlignRightMid, -36, 0)

	statusLbl := wasmkit.LabelCreate(hdr)
	wasmkit.ObjSetStyle(statusLbl, wasmkit.PropTextFontId, wasmkit.FontSimSun14Cjk, wasmkit.PartMain)
	wasmkit.ObjSetStyle(statusLbl, wasmkit.PropTextColor, 0x64748B, wasmkit.PartMain)
	wasmkit.LabelSetText(statusLbl, "同步")
	wasmkit.ObjAlign(statusLbl, wasmkit.AlignRightMid, 0, 0)

	// 2. Hero Weather Card
	hero := makeLightCard(scr, 86, 12)
	wasmkit.ObjSetStyle(hero, wasmkit.PropPadLeft, 12, wasmkit.PartMain)
	wasmkit.ObjSetStyle(hero, wasmkit.PropPadRight, 10, wasmkit.PartMain)

	tempLbl := wasmkit.LabelCreate(hero)
	wasmkit.ObjSetStyle(tempLbl, wasmkit.PropTextFontId, wasmkit.FontMontserrat32, wasmkit.PartMain)
	wasmkit.ObjSetStyle(tempLbl, wasmkit.PropTextColor, 0x0F172A, wasmkit.PartMain)
	wasmkit.LabelSetText(tempLbl, "--.-°C")
	wasmkit.ObjAlign(tempLbl, wasmkit.AlignTopLeft, 0, 4)

	condLbl := wasmkit.LabelCreate(hero)
	wasmkit.ObjSetStyle(condLbl, wasmkit.PropTextFontId, wasmkit.FontSimSun16Cjk, wasmkit.PartMain)
	wasmkit.ObjSetStyle(condLbl, wasmkit.PropTextColor, 0x0284C7, wasmkit.PartMain)
	wasmkit.LabelSetText(condLbl, "更新中...")
	wasmkit.ObjAlign(condLbl, wasmkit.AlignBottomLeft, 0, -4)

	badgeBox := wasmkit.ObjCreate(hero)
	wasmkit.ObjSetSize(badgeBox, 56, 56)
	wasmkit.ObjSetStyle(badgeBox, wasmkit.PropBgColor, 0xE0F2FE, wasmkit.PartMain)
	wasmkit.ObjSetStyle(badgeBox, wasmkit.PropBgOpa, 255, wasmkit.PartMain)
	wasmkit.ObjSetStyle(badgeBox, wasmkit.PropBorderWidth, 0, wasmkit.PartMain)
	wasmkit.ObjSetStyle(badgeBox, wasmkit.PropRadius, 28, wasmkit.PartMain)
	wasmkit.ObjRemoveFlag(badgeBox, wasmkit.FlagScrollable)
	wasmkit.ObjAlign(badgeBox, wasmkit.AlignRightMid, 0, 0)

	badgeArc := wasmkit.ArcCreate(badgeBox)
	wasmkit.ObjSetSize(badgeArc, 48, 48)
	wasmkit.ObjAlign(badgeArc, wasmkit.AlignCenter, 0, 0)
	wasmkit.ArcSetRange(badgeArc, 0, 360)
	wasmkit.ArcSetValue(badgeArc, 260)
	wasmkit.ObjSetStyle(badgeArc, wasmkit.PropArcWidth, 5, wasmkit.PartMain)
	wasmkit.ObjSetStyle(badgeArc, wasmkit.PropArcWidth, 5, wasmkit.PartIndicator)
	wasmkit.ObjSetStyle(badgeArc, wasmkit.PropArcColor, 0xFFFFFF, wasmkit.PartMain)
	wasmkit.ObjSetStyle(badgeArc, wasmkit.PropArcColor, 0x0284C7, wasmkit.PartIndicator)
	wasmkit.ObjSetStyle(badgeArc, wasmkit.PropBgOpa, 0, wasmkit.PartKnob)
	wasmkit.ObjRemoveFlag(badgeArc, wasmkit.FlagClickable)

	badgeGlyph := wasmkit.LabelCreate(badgeBox)
	wasmkit.ObjSetStyle(badgeGlyph, wasmkit.PropTextFontId, wasmkit.FontMontserrat12, wasmkit.PartMain)
	wasmkit.ObjSetStyle(badgeGlyph, wasmkit.PropTextColor, 0x0369A1, wasmkit.PartMain)
	wasmkit.LabelSetText(badgeGlyph, "SYNC")
	wasmkit.ObjAlign(badgeGlyph, wasmkit.AlignCenter, 0, 0)

	// 3. Metrics Row (Humidity + Wind)
	row := wasmkit.ObjCreate(scr)
	wasmkit.ObjSetSize(row, wasmkit.Pct(100), 60)
	wasmkit.ObjSetStyle(row, wasmkit.PropBgOpa, 0, wasmkit.PartMain)
	wasmkit.ObjSetStyle(row, wasmkit.PropBorderWidth, 0, wasmkit.PartMain)
	wasmkit.ObjSetStyle(row, wasmkit.PropPadAll, 0, wasmkit.PartMain)
	wasmkit.ObjSetStyle(row, wasmkit.PropPadColumn, 6, wasmkit.PartMain)
	wasmkit.ObjSetFlexFlow(row, wasmkit.FlexFlowRow)
	wasmkit.ObjRemoveFlag(row, wasmkit.FlagScrollable)

	cHum := makeLightCard(row, wasmkit.Pct(100), 10)
	wasmkit.ObjSetFlexGrow(cHum, 1)
	wasmkit.ObjSetFlexFlow(cHum, wasmkit.FlexFlowColumn)
	wasmkit.ObjSetFlexAlign(cHum, wasmkit.FlexAlignSpaceBetween, wasmkit.FlexAlignStart, wasmkit.FlexAlignCenter)

	humLbl := wasmkit.LabelCreate(cHum)
	wasmkit.ObjSetStyle(humLbl, wasmkit.PropTextFontId, wasmkit.FontSimSun14Cjk, wasmkit.PartMain)
	wasmkit.ObjSetStyle(humLbl, wasmkit.PropTextColor, 0x334155, wasmkit.PartMain)
	wasmkit.LabelSetText(humLbl, "水份 --%")

	humBar := wasmkit.BarCreate(cHum)
	wasmkit.ObjSetSize(humBar, wasmkit.Pct(100), 9)
	wasmkit.BarSetRange(humBar, 0, 100)
	wasmkit.BarSetValue(humBar, 0, 0)
	wasmkit.ObjSetStyle(humBar, wasmkit.PropBgColor, 0xE2E8F0, wasmkit.PartMain)
	wasmkit.ObjSetStyle(humBar, wasmkit.PropBgColor, 0x0EA5E9, wasmkit.PartIndicator)

	cWind := makeLightCard(row, wasmkit.Pct(100), 10)
	wasmkit.ObjSetFlexGrow(cWind, 1)
	wasmkit.ObjSetFlexFlow(cWind, wasmkit.FlexFlowColumn)
	wasmkit.ObjSetFlexAlign(cWind, wasmkit.FlexAlignSpaceBetween, wasmkit.FlexAlignStart, wasmkit.FlexAlignCenter)

	windLbl := wasmkit.LabelCreate(cWind)
	wasmkit.ObjSetStyle(windLbl, wasmkit.PropTextFontId, wasmkit.FontSimSun14Cjk, wasmkit.PartMain)
	wasmkit.ObjSetStyle(windLbl, wasmkit.PropTextColor, 0x334155, wasmkit.PartMain)
	wasmkit.LabelSetText(windLbl, "風速 --")

	feelLbl := wasmkit.LabelCreate(cWind)
	wasmkit.ObjSetStyle(feelLbl, wasmkit.PropTextFontId, wasmkit.FontSimSun14Cjk, wasmkit.PartMain)
	wasmkit.ObjSetStyle(feelLbl, wasmkit.PropTextColor, 0x64748B, wasmkit.PartMain)
	wasmkit.LabelSetText(feelLbl, "体感 --C")

	// 4. Footer Card with Refresh Button
	foot := makeLightCard(scr, 32, 10)
	wasmkit.ObjSetStyle(foot, wasmkit.PropPadLeft, 10, wasmkit.PartMain)
	wasmkit.ObjSetStyle(foot, wasmkit.PropPadRight, 4, wasmkit.PartMain)
	wasmkit.ObjSetStyle(foot, wasmkit.PropPadTop, 3, wasmkit.PartMain)
	wasmkit.ObjSetStyle(foot, wasmkit.PropPadBottom, 3, wasmkit.PartMain)

	footLbl := wasmkit.LabelCreate(foot)
	wasmkit.ObjSetStyle(footLbl, wasmkit.PropTextFontId, wasmkit.FontSimSun14Cjk, wasmkit.PartMain)
	wasmkit.ObjSetStyle(footLbl, wasmkit.PropTextColor, 0x64748B, wasmkit.PartMain)
	wasmkit.LabelSetText(footLbl, "Go / Open-Meteo")
	wasmkit.ObjAlign(footLbl, wasmkit.AlignLeftMid, 0, 0)

	btn := wasmkit.BtnCreate(foot)
	wasmkit.ObjSetSize(btn, 52, 24)
	wasmkit.ObjSetStyle(btn, wasmkit.PropRadius, 8, wasmkit.PartMain)
	wasmkit.ObjSetStyle(btn, wasmkit.PropBgColor, 0x0284C7, wasmkit.PartMain)
	wasmkit.ObjSetStyle(btn, wasmkit.PropBgOpa, 255, wasmkit.PartMain)
	wasmkit.ObjAlign(btn, wasmkit.AlignRightMid, 0, 0)
	wasmkit.ObjAddEvent(btn, wasmkit.EventClicked, cbRefresh)

	btnLbl := wasmkit.LabelCreate(btn)
	wasmkit.ObjSetStyle(btnLbl, wasmkit.PropTextFontId, wasmkit.FontSimSun14Cjk, wasmkit.PartMain)
	wasmkit.ObjSetStyle(btnLbl, wasmkit.PropTextColor, 0xFFFFFF, wasmkit.PartMain)
	wasmkit.LabelSetText(btnLbl, "更新")
	wasmkit.ObjAlign(btnLbl, wasmkit.AlignCenter, 0, 0)

	bootTimer := wasmkit.TimerCreate(120, cbBoot)

	return &weatherUI{
		cityLbl:    cityLbl,
		statusLed:  statusLed,
		statusLbl:  statusLbl,
		tempLbl:    tempLbl,
		condLbl:    condLbl,
		badgeBox:   badgeBox,
		badgeArc:   badgeArc,
		badgeGlyph: badgeGlyph,
		humLbl:     humLbl,
		humBar:     humBar,
		windLbl:    windLbl,
		feelLbl:    feelLbl,
		footLbl:    footLbl,
		bootTimer:  bootTimer,
		city:       "Shanghai",
		lat:        31.2304,
		lon:        121.4737,
	}
}

func resolveLocation(u *weatherUI) {
	if u.hasGeo {
		return
	}
	status, body, err := wasmkit.HTTPGet("http://ip-api.com/json/?fields=status,city,lat,lon", 5000)
	if err != nil || status != 200 {
		return
	}
	s := string(body)
	if st, ok := jsonString(s, "status"); ok && st == "success" {
		if city, ok := jsonString(s, "city"); ok && city != "" {
			u.city = city
		}
		if lat, ok := jsonFloat(s, "lat"); ok {
			u.lat = lat
		}
		if lon, ok := jsonFloat(s, "lon"); ok {
			u.lon = lon
		}
		u.hasGeo = true
	}
}

func fetchAndUpdateWeather(u *weatherUI) {
	wasmkit.LedSet(u.statusLed, 0xF59E0B, 255)
	wasmkit.LabelSetText(u.statusLbl, "更新")

	resolveLocation(u)
	wasmkit.LabelSetText(u.cityLbl, u.city)

	url := "https://api.open-meteo.com/v1/forecast?latitude=" +
		strconv.FormatFloat(u.lat, 'f', 4, 64) +
		"&longitude=" +
		strconv.FormatFloat(u.lon, 'f', 4, 64) +
		"&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m&timezone=auto"

	status, body, err := wasmkit.HTTPGet(url, 8000)
	if err != nil || status != 200 {
		wasmkit.LedSet(u.statusLed, 0xEF4444, 255)
		wasmkit.LabelSetText(u.statusLbl, "未通")
		wasmkit.LabelSetText(u.condLbl, "未通 重來")
		if err != nil {
			wasmkit.LabelSetText(u.footLbl, err.Error())
		} else {
			wasmkit.LabelSetText(u.footLbl, "HTTP "+strconv.Itoa(status))
		}
		return
	}

	curSec := jsonSection(string(body), "current")
	temp, okT := jsonFloat(curSec, "temperature_2m")
	humF, okH := jsonFloat(curSec, "relative_humidity_2m")
	appT, okA := jsonFloat(curSec, "apparent_temperature")
	wmoF, okW := jsonFloat(curSec, "weather_code")
	wind, okWd := jsonFloat(curSec, "wind_speed_10m")

	if !okT {
		wasmkit.LedSet(u.statusLed, 0xEF4444, 255)
		wasmkit.LabelSetText(u.statusLbl, "出错")
		return
	}
	if !okH {
		humF = 50
	}
	if !okA {
		appT = temp
	}
	if !okW {
		wmoF = 0
	}
	if !okWd {
		wind = 0
	}

	desc, glyph, bgHex, accentHex, arcVal := describeWMO(int(math.Round(wmoF)))

	wasmkit.LedSet(u.statusLed, 0x16A34A, 255)
	wasmkit.LabelSetText(u.statusLbl, "正常")
	wasmkit.LabelSetText(u.tempLbl, strconv.FormatFloat(temp, 'f', 1, 64)+"°C")
	wasmkit.LabelSetText(u.condLbl, desc)

	wasmkit.ObjSetStyle(u.badgeBox, wasmkit.PropBgColor, bgHex, wasmkit.PartMain)
	wasmkit.ObjSetStyle(u.badgeArc, wasmkit.PropArcColor, accentHex, wasmkit.PartIndicator)
	wasmkit.ArcSetValue(u.badgeArc, arcVal)
	wasmkit.ObjSetStyle(u.badgeGlyph, wasmkit.PropTextColor, accentHex, wasmkit.PartMain)
	wasmkit.LabelSetText(u.badgeGlyph, glyph)

	hum := int(math.Round(humF))
	if hum < 0 {
		hum = 0
	} else if hum > 100 {
		hum = 100
	}
	wasmkit.LabelSetText(u.humLbl, "水份 "+strconv.Itoa(hum)+"%")
	wasmkit.BarSetValue(u.humBar, int32(hum), 1)
	wasmkit.LabelSetText(u.windLbl, "風速 "+strconv.FormatFloat(math.Round(wind), 'f', 0, 64)+"km/h")
	wasmkit.LabelSetText(u.feelLbl, "体感 "+strconv.FormatFloat(math.Round(appT), 'f', 0, 64)+"C")
	wasmkit.LabelSetText(u.footLbl, "Open-Meteo / 实时")
	wasmkit.SysLog("[weather-go] " + u.city + " " + strconv.FormatFloat(temp, 'f', 1, 64) + "C")
}

//go:wasmexport on_init
func onInit() int32 {
	ui = buildLightUI()
	wasmkit.SysLog("[weather-go] light theme UI initialized")
	return 0
}

//go:wasmexport on_event
func onEvent(cbID, objH, code, value int32) int32 {
	if ui == nil {
		return -1
	}
	if cbID == cbBoot {
		if ui.bootTimer > 0 {
			wasmkit.TimerDelete(ui.bootTimer)
			ui.bootTimer = 0
		}
		fetchAndUpdateWeather(ui)
		if ui.pollTimer == 0 {
			ui.pollTimer = wasmkit.TimerCreate(60000, cbRefresh)
		}
		return 0
	}
	if cbID == cbRefresh {
		fetchAndUpdateWeather(ui)
	}
	return 0
}

func main() {}
