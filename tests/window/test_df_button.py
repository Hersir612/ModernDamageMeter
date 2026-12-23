# SPDX-License-Identifier: GPL-3.0-or-later
"""The widget mock accepts SetBackgroundColor even when the real button has no BackLayer."""
from pathlib import Path
from xml.etree import ElementTree as ET

template = Path("Widgets/DF/DFButton.(WidgetButton).xdb")
button = ET.parse(template)
for slot in ("BackLayer", "Variants/Item/StateNormal/LayerMain", "Variants/Item/StatePushed/LayerMain"):
    layer = button.find(slot)
    if layer is None or not layer.get("href"):
        raise SystemExit(f"DFButton requires {slot}")
    path = template.parent / layer.get("href")
    texture = ET.parse(path).getroot()
    if texture.tag != "WidgetLayerSimpleTexture" or int(texture.findtext("Color", "0xffffffff"), 0) >> 24:
        raise SystemExit(f"DFButton requires a transparent texture for {slot} ({path})")
print("PASS DFButton background and click layers")
