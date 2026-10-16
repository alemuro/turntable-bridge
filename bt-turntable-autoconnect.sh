#!/bin/bash
DEVICE_MAC="${TURNTABLE_MAC:-AD:60:17:9B:D5:AC}"

echo "Starting Bluetooth autoconnect daemon for $DEVICE_MAC..."

bluetoothctl power on >/dev/null 2>&1
bluetoothctl discoverable on >/dev/null 2>&1
bluetoothctl pairable on >/dev/null 2>&1

WAS_CONNECTED=0

while true; do
    IS_CONNECTED=0
    if bluetoothctl info "$DEVICE_MAC" 2>/dev/null | grep -q "Connected: yes"; then
        IS_CONNECTED=1
    fi

    if [ "$IS_CONNECTED" -eq 1 ]; then
        if [ "$WAS_CONNECTED" -eq 0 ]; then
            echo "[$(date)] Turntable connected! Setting audio routing to EQ..."
            WAS_CONNECTED=1
            # Wait for PulseAudio to register the bluetooth source
            sleep 2
            BT_SOURCE=$(pactl list sources short 2>/dev/null | grep "bluez_source" | awk '{print $2}' | head -n 1)
            if [ -n "$BT_SOURCE" ]; then
                # Get configured input gain (default 85% to prevent clipping/distortion)
                GAIN_VOL="85%"
                if [ -f /etc/phonos-eq.json ]; then
                    SAVED_GAIN=$(python3 -c "import json; d=json.load(open('/etc/phonos-eq.json')); print(d.get('gain', 85))" 2>/dev/null || true)
                    if [ -n "$SAVED_GAIN" ]; then
                        GAIN_VOL="${SAVED_GAIN}%"
                    fi
                fi
                pactl set-source-volume "$BT_SOURCE" "$GAIN_VOL" 2>/dev/null || true
                echo "[$(date)] Set Bluetooth input volume to $GAIN_VOL (anti-clipping protection)"

                # Unload any existing loopback and route Bluetooth source to the LADSPA equalizer sink
                for mod in $(pactl list modules short 2>/dev/null | grep "module-loopback" | awk '{print $1}'); do
                    pactl unload-module "$mod" 2>/dev/null || true
                done
                pactl load-module module-loopback source="$BT_SOURCE" sink="turntable_eq" latency_msec=30 >/dev/null 2>&1 || true
                echo "[$(date)] Routed $BT_SOURCE -> turntable_eq"
            fi

            # Ensure DarkIce is running and streaming turntable_out.monitor
            if ! pgrep -x darkice >/dev/null; then
                darkice -c /etc/darkice.cfg >/dev/null 2>&1 &
                echo "[$(date)] Started DarkIce streamer"
            fi
        fi
        sleep 4
    else
        if [ "$WAS_CONNECTED" -eq 1 ]; then
            echo "[$(date)] Turntable disconnected. Cleaning loopback."
            for mod in $(pactl list modules short 2>/dev/null | grep "module-loopback" | awk '{print $1}'); do
                pactl unload-module "$mod" 2>/dev/null || true
            done
            WAS_CONNECTED=0
        fi

        # Attempt connection with timeout
        timeout 5 bluetoothctl connect "$DEVICE_MAC" >/dev/null 2>&1
        sleep 3
    fi
done
