# AtomS3 Sensor Display
import json
import math
import string

# Die Drehung steht in der Einstellung DisplayRotate (bleibt ueber Neustart erhalten)
# und wird beim Start vom Display-Treiber selbst gesetzt - hier nicht ueberschreiben.
# Die Versaetze :0-:3 in display.ini gelten fuer Start und Laufzeit gleichermassen.
tasmota.cmd("DisplayInvert 1")

var scr = lv.screen_active()
scr.set_style_bg_color(lv.color_hex(0x000000), 0)

# Titel
var title = lv.label(scr)
# Kennung der Drehrichtung (R0-R3) im Titel, damit Raender je Richtung zuordenbar sind
title.set_text("SENSOR DATA R" + str(tasmota.cmd("DisplayRotate")["DisplayRotate"]))
title.set_style_text_color(lv.color_hex(0xFF0000), 0)
title.align(lv.ALIGN_TOP_MID, 0, 5)

# Display um 90 Grad weiterdrehen (0 -> 1 -> 2 -> 3 -> 0), ohne Neustart.
# DisplayRotate initialisiert den Treiber neu und setzt dabei die Invertierung
# zurueck (Bild weiss) -> DisplayInvert 1 wieder setzen. LVGL zeichnet danach nur
# geaenderte Bereiche -> ganzen Bildschirm ungueltig machen, sonst bleiben Reste.
# DisplayRotate ist eine Einstellung und bleibt ueber Neustart/Stromtrennung erhalten.
def rotate_display()
    var rot = (tasmota.cmd("DisplayRotate")["DisplayRotate"] + 1) % 4
    tasmota.cmd("DisplayRotate " + str(rot))
    tasmota.cmd("DisplayInvert 1")
    title.set_text("SENSOR DATA R" + str(rot))
    lv.screen_active().invalidate()
end

# Geraetetaste = die Display-Flaeche (Button1). SetOption73 1 trennt die Taste von
# POWER1/POWER2 und meldet stattdessen {"Button1":{"Action":"SINGLE"|"DOUBLE"}}.
#   Einfacher Druck -> Display drehen
#   Doppelklick     -> Display an/aus (POWER2, wie vorher)
tasmota.cmd("SetOption73 1")
tasmota.add_rule("Button1#Action=SINGLE", def (value, trigger, msg) rotate_display() end)
tasmota.add_rule("Button1#Action=DOUBLE", def (value, trigger, msg) tasmota.cmd("Power2 TOGGLE") end)

# Pool von generischen Labels (max. 4 Sensoren)
var label_pool = []
for i:0..3
    var lbl = lv.label(scr)
    lbl.set_style_text_color(lv.color_hex(0xFFFFFF), 0)
    lbl.align(lv.ALIGN_TOP_LEFT, -200, -200)  # Initial außerhalb des Bildschirms
    label_pool.push(lbl)
end

# Sensor-Definitionen
var sensor_configs = [
    {"name": "MLX90614", "key": "OBJTMP", "label": "IR", "unit": "C", "color": 0xFF5500},
    {"name": "MLX90614", "key": "AMBTMP", "label": "Amb", "unit": "C", "color": 0xFFFF00},
    {"name": "SHT4X", "key": "Temperature", "label": "Temp", "unit": "C", "color": 0x00FF00},
    {"name": "SHT4X", "key": "Humidity", "label": "Hum", "unit": "%", "color": 0x00AAFF}
]
# Luftdruck (BMP280) wird bewusst nicht angezeigt.

# --- VPD (Blatt-VPD) als eigener Wert unten ---
# Saettigungsdampfdruck nach Magnus/Tetens, T in Grad C, Ergebnis in kPa
def svp_kpa(t)
    return 0.6108 * math.exp((17.27 * t) / (t + 237.3))
end

# Blatt-VPD = SVP(Blatt) - SVP(Luft) * rF/100
# Blatt = MLX90614 OBJTMP (IR), Luft = SHT4X (AMBTMP ist die Sensor-Eigentemperatur, nicht die Luft)
def leaf_vpd(t_leaf, t_air, rh)
    return svp_kpa(t_leaf) - svp_kpa(t_air) * (rh / 100.0)
end

# Ampel: gruen 0.8-1.2 kPa, gelb daneben, rot unter 0.4 / ueber 1.6
def vpd_color(vpd)
    if vpd < 0.4 || vpd > 1.6
        return 0xFF3030
    elif vpd < 0.8 || vpd > 1.2
        return 0xFFCC00
    end
    return 0x00DD44
end

# Trennlinie und VPD-Zeile
var vpd_sep = lv.obj(scr)
vpd_sep.set_size(118, 1)
vpd_sep.set_style_bg_color(lv.color_hex(0x555555), 0)
vpd_sep.set_style_border_width(0, 0)
vpd_sep.set_style_radius(0, 0)
vpd_sep.align(lv.ALIGN_TOP_MID, 0, 104)

var vpd_label = lv.label(scr)
vpd_label.set_text("VPD: --")
vpd_label.set_style_text_color(lv.color_hex(0x888888), 0)
vpd_label.align(lv.ALIGN_TOP_LEFT, 5, 108)

def update_vpd(sensors)
    var ir = sensors.find("MLX90614", {})
    var env = sensors.find("SHT4X", {})
    if ir.contains("OBJTMP") && env.contains("Temperature") && env.contains("Humidity")
        var vpd = leaf_vpd(real(ir["OBJTMP"]), real(env["Temperature"]), real(env["Humidity"]))
        vpd_label.set_text(string.format("VPD: %.2f kPa", vpd))
        vpd_label.set_style_text_color(lv.color_hex(vpd_color(vpd)), 0)
    else
        vpd_label.set_text("VPD: --")
        vpd_label.set_style_text_color(lv.color_hex(0x888888), 0)
    end
end

# Update-Funktion mit Hot-Plug-Unterstützung
def update_sensors()
    var sensors = json.load(tasmota.read_sensors())

    if sensors != nil
        var label_index = 0
        var y_pos = 25  # Start Y-Position

        # Durch alle Sensor-Konfigurationen gehen
        for config : sensor_configs
            var sensor_name = config["name"]

            # Prüfen ob Sensor vorhanden ist
            if sensors.contains(sensor_name)
                var sensor_data = sensors[sensor_name]
                var key = config["key"]

                # Prüfen ob der spezifische Wert existiert
                if sensor_data.contains(key)
                    var value = sensor_data[key]
                    var text = config["label"] + ": " + str(value) + " " + config["unit"]

                    # Label aus Pool verwenden
                    if label_index < 4
                        var lbl = label_pool[label_index]
                        lbl.set_text(text)
                        lbl.set_style_text_color(lv.color_hex(config["color"]), 0)
                        lbl.align(lv.ALIGN_TOP_LEFT, 5, y_pos)  # Sichtbar machen

                        label_index += 1
                        y_pos += 20  # Nächste Position
                    end
                end
            end
        end

        # Ungenutzte Labels außerhalb des Bildschirms verstecken
        while label_index < 4
            label_pool[label_index].align(lv.ALIGN_TOP_LEFT, -200, -200)
            label_index += 1
        end

        update_vpd(sensors)
    end

    # Timer neu starten für nächstes Update
    tasmota.set_timer(2000, update_sensors)
end

# Ersten Update starten
update_sensors()

# Dimmer-Slider und Dim-Button aus Web-UI ausblenden
# o1 = Power Button 1 (Dim), .r = Slider-Container
# o2 (Display Button) bleibt sichtbar
# Zusaetzlich Button "Display drehen": la() schickt &m_rot=1, web_sensor() wertet es aus
import webserver
class HideDimmer : Driver
    def web_add_main_button()
        webserver.content_send("<style>#o1,.r{display:none!important}</style>")
        webserver.content_send("<p></p><button onclick='la(\"&m_rot=1\");'>Display drehen</button>")
    end

    def web_sensor()
        if webserver.has_arg("m_rot")
            rotate_display()
        end
    end
end
tasmota.add_driver(HideDimmer())
