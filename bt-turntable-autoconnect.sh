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
        CARD_NAME="bluez_card.${DEVICE_MAC//:/_}"
        # Ensure card is in high-fidelity A2DP source profile
        pactl set-card-profile "$CARD_NAME" a2dp_source >/dev/null 2>&1 || true

        BT_SOURCE=$(pactl list sources short 2>/dev/null | grep "bluez_source" | awk '{print $2}' | head -n 1)

        # Check if loopback is active; if not, create it
        HAS_LOOPBACK=$(pactl list modules short 2>/dev/null | grep "module-loopback" || true)

        if [ -n "$BT_SOURCE" ] && [ -z "$HAS_LOOPBACK" ]; then
            EQ_SINK=$(pactl list sinks short 2>/dev/null | grep -E "turntable_eq" | awk '{print $2}' | tail -n 1)
            [ -z "$EQ_SINK" ] && EQ_SINK="turntable_out"
            echo "[$(date)] Setting up clean audio loopback $BT_SOURCE -> $EQ_SINK..."

            # Apply gain volume
            GAIN_VOL="85%"
            if [ -f /etc/phonos-eq.json ]; then
                SAVED_GAIN=$(python3 -c "import json; d=json.load(open('/etc/phonos-eq.json')); print(d.get('gain', 85))" 2>/dev/null || true)
                if [ -n "$SAVED_GAIN" ]; then
                    GAIN_VOL="${SAVED_GAIN}%"
                fi
            fi
            pactl set-source-volume "$BT_SOURCE" "$GAIN_VOL" 2>/dev/null || true

            # Ensure any duplicate loopbacks are cleaned first
            for mod in $(pactl list modules short 2>/dev/null | grep "module-loopback" | awk '{print $1}'); do
                pactl unload-module "$mod" 2>/dev/null || true
            done

            # Attach stereo loopback to active EQ sink with 100ms jitter buffer
            pactl load-module module-loopback source="$BT_SOURCE" sink="$EQ_SINK" latency_msec=100 adjust_time=5 >/dev/null 2>&1 || true
            echo "[$(date)] Connected clean loopback: $BT_SOURCE -> $EQ_SINK"
        fi

        # Ensure active loopback routes to EQ_SINK (not directly to turntable_out)
        EQ_SINK=$(pactl list sinks short 2>/dev/null | grep -E "turntable_eq" | awk '{print $2}' | tail -n 1)
        if [ -n "$EQ_SINK" ]; then
            for inp in $(pactl list sink-inputs short 2>/dev/null | grep -i loopback | awk '{print $1}'); do
                pactl move-sink-input "$inp" "$EQ_SINK" 2>/dev/null || true
            done
        fi

        # Ensure DarkIce captures turntable_out.monitor
        for so in $(pactl list source-outputs short 2>/dev/null | grep -i darkice | awk '{print $1}'); do
            pactl move-source-output "$so" turntable_out.monitor >/dev/null 2>&1 || true
        done

        if [ "$WAS_CONNECTED" -eq 0 ]; then
            echo "[$(date)] Turntable connected! (MAC: $DEVICE_MAC)"
            WAS_CONNECTED=1
            # Ensure DarkIce is running
            if ! pgrep -x darkice >/dev/null; then
                PULSE_SOURCE=turntable_out.monitor darkice -c /etc/darkice.cfg >/dev/null 2>&1 &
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
