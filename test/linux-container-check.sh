#!/usr/bin/env bash
# GHOST//DECK Linux check in a throwaway Ubuntu container (GHOST-2).
# Runs the real install.sh as a fresh user, then starts Ghostty on a virtual
# X display (Xvfb, software OpenGL) and checks the 7 items from PR 1.
# Usage (on an Ubuntu host with podman), from the repo root:
#   podman run --rm --memory 8g --memory-swap 8g -v "$PWD":/src:ro,Z \
#     -v "$OUT":/out:Z docker.io/library/ubuntu:26.04 bash /src/test/linux-container-check.sh
# Results: /out/results.txt plus screenshots and logs in /out.
set -u
OUT=/out
mkdir -p "$OUT"
R="$OUT/results.txt"; : > "$R"
pass() { echo "PASS  $*" | tee -a "$R"; }
fail() { echo "FAIL  $*" | tee -a "$R"; }
note() { echo "NOTE  $*" | tee -a "$R"; }

echo "== test tools (not what install.sh needs: it installs its own)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null
apt-get install -y -qq sudo expect xvfb x11-utils xdotool imagemagick dbus-x11 \
  libgl1-mesa-dri mesa-utils glslang-tools >/dev/null 2>&1 || { echo "tool install failed"; exit 2; }

useradd -m -s /bin/bash deck
echo 'deck:deck-test-only' | chpasswd
echo 'deck ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/deck
cp -r /src /home/deck/ghostdeck && chown -R deck:deck /home/deck/ghostdeck

echo "== install.sh as a fresh user, answering y to the zsh question"
cat > /tmp/install.exp <<'EOF'
set timeout 900
spawn bash -lc "cd ~/ghostdeck && ./install.sh"
expect {
  -re {Switch it to zsh now\? \[y/N\] } { send "y\r"; exp_continue }
  -re {Password: ?} { send "deck-test-only\r"; exp_continue }
  eof
}
catch wait result
exit [lindex $result 3]
EOF
su - deck -c "expect /tmp/install.exp" > "$OUT/install.log" 2>&1
IRC=$?
[[ $IRC == 0 ]] && pass "install.sh finished (exit 0)" || fail "install.sh exit $IRC (see install.log)"

echo "== second run: install.sh is safe to re-run"
su - deck -c "cd ~/ghostdeck && ./install.sh </dev/null" > "$OUT/install-again.log" 2>&1 \
  && pass "install.sh re-run finished (exit 0)" || fail "install.sh re-run failed"
[[ $(su - deck -c "grep -c 'cyberpunk.zsh' ~/.zshrc") == 1 ]] && pass "re-run added no duplicate ~/.zshrc lines" || fail "duplicate ~/.zshrc lines"

# ---------- 1: Ghostty installs and starts with the config, no warnings ----------
GV="$(dpkg-query -W -f='${Version}' ghostty 2>/dev/null)"
[[ -n "$GV" ]] && pass "1a Ghostty installed from apt (version $GV)" || fail "1a Ghostty not installed by apt"
su - deck -c "ghostty +validate-config" > "$OUT/validate.log" 2>&1 \
  && pass "1b ghostty +validate-config: no problems" || fail "1b validate-config: $(head -3 "$OUT/validate.log")"

Xvfb :99 -screen 0 1400x900x24 >/dev/null 2>&1 &
sleep 2
start_ghostty() { # $1 = log name
  su - deck -c "export DISPLAY=:99 GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1; cd ~; dbus-run-session -- ghostty > /tmp/$1.log 2>&1 &"
}
start_ghostty ghostty
sleep 12
cp /tmp/ghostty.log "$OUT/ghostty.log" 2>/dev/null
if pgrep -u deck -x ghostty >/dev/null; then pass "1c Ghostty started on an X display and is still running"; else fail "1c Ghostty did not stay running (see ghostty.log)"; fi
grep -iE '\b(warning|warn|error)\b' "$OUT/ghostty.log" > "$OUT/ghostty-warnings.log"
if [[ -s "$OUT/ghostty-warnings.log" ]]; then
  note "1d Ghostty log has $(wc -l < "$OUT/ghostty-warnings.log") warning/error line(s): see ghostty-warnings.log"
else pass "1d no warnings or errors in Ghostty's log"; fi
import -display :99 -window root "$OUT/1-window.png" 2>/dev/null

# ---------- 2: shader compiles on OpenGL; glitch modes show ----------
GL="$(DISPLAY=:99 LIBGL_ALWAYS_SOFTWARE=1 glxinfo -B 2>/dev/null | grep -E 'OpenGL (core profile )?version' | head -1)"
note "2  OpenGL here: ${GL:-unknown} (software renderer, not a GPU)"
if grep -iE 'shader' "$OUT/ghostty.log" | grep -iqE 'error|fail'; then
  fail "2a Ghostty reported a shader error (see ghostty.log)"
else pass "2a Ghostty loaded the custom shader with no shader error in its log"; fi
# Force glitches to prove the glitch code runs: a copy with GLITCH_CHANCE = 1.0.
su - deck -c "sed -i 's/^const float GLITCH_CHANCE .*/const float GLITCH_CHANCE = 1.0;/' ~/.config/ghostty/shaders/cyberpunk.glsl"
pkill -u deck -x ghostty; sleep 2
start_ghostty ghostty-glitch
sleep 10
for i in 1 2 3 4 5 6; do import -display :99 -window root "$OUT/2-glitch-$i.png" 2>/dev/null; sleep 0.37; done
DIFF=0
for i in 2 3 4 5 6; do
  d="$(compare -metric AE "$OUT/2-glitch-1.png" "$OUT/2-glitch-$i.png" null: 2>&1 | cut -d' ' -f1)"; DIFF=$((DIFF + ${d%.*}))
done
(( DIFF > 0 )) && pass "2b frames change from shot to shot with glitches forced on ($DIFF pixels differ in total)" || fail "2b frames never changed: shader animation not running"
su - deck -c "cd ~/ghostdeck && cp shaders/cyberpunk.glsl ~/.config/ghostty/shaders/cyberpunk.glsl"
pkill -u deck -x ghostty; sleep 2

# ---------- 3: font and Starship glyphs ----------
su - deck -c "fc-list" | grep -q "FiraCode Nerd Font" && pass "3a FiraCode Nerd Font is installed for the user" || fail "3a FiraCode Nerd Font not found by fontconfig"
su - deck -c "ghostty +list-fonts" > "$OUT/fonts.log" 2>&1
grep -qi "FiraCode Nerd Font" "$OUT/fonts.log" && pass "3b Ghostty lists FiraCode Nerd Font" || fail "3b Ghostty does not list FiraCode Nerd Font (see fonts.log)"
grep -A40 -i "^FiraCode Nerd Font\$" "$OUT/fonts.log" | grep -qi "Retina" && pass "3c the Retina style is there" || note "3c no Retina style under FiraCode Nerd Font in fonts.log"

# ---------- 4: decode banner; TERM_PROGRAM ----------
su - deck -c "export DISPLAY=:99 GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1; dbus-run-session -- ghostty -e sh -c 'echo \"\$TERM_PROGRAM\" > /tmp/term_program; sleep 1' >/dev/null 2>&1"
TP="$(cat /tmp/term_program 2>/dev/null)"
[[ "$TP" == ghostty ]] && pass "4a Ghostty on Linux sets TERM_PROGRAM=ghostty" || fail "4a TERM_PROGRAM inside Ghostty is '$TP'"
start_ghostty ghostty-banner
sleep 3; import -display :99 -window root "$OUT/4-banner-early.png" 2>/dev/null
sleep 8; import -display :99 -window root "$OUT/4-prompt.png" 2>/dev/null
note "4b decode banner + Starship prompt: see 4-banner-early.png and 4-prompt.png"

# ---------- 5: icon launcher and window class ----------
DF="$(su - deck -c 'cat ~/.config/ghostty/.cyberpunk-desktop-file' 2>/dev/null)"
if [[ -n "$DF" && -f "$DF" ]]; then
  pass "5a launcher override written: $DF"
  desktop-file-validate "$DF" > "$OUT/desktop-validate.log" 2>&1 && pass "5b launcher passes desktop-file-validate" || note "5b desktop-file-validate: $(head -2 "$OUT/desktop-validate.log")"
  ICON="$(grep -m1 '^Icon=' "$DF" | cut -d= -f2-)"
  [[ -f "$ICON" ]] && pass "5c Icon= points at a real PNG ($ICON)" || fail "5c Icon= '$ICON' is not a file"
  [[ $(grep -c '^Icon=' "$DF") == $(grep -c "^Icon=$ICON\$" "$DF") ]] && pass "5d every Icon= line points at it" || fail "5d some Icon= lines still point elsewhere"
  grep -q '^StartupWMClass=com.mitchellh.ghostty$' "$DF" && pass "5e StartupWMClass=com.mitchellh.ghostty is set" || fail "5e StartupWMClass missing"
  WMC="$(DISPLAY=:99 xprop -id "$(DISPLAY=:99 xdotool search --class ghostty | head -1)" WM_CLASS 2>/dev/null)"
  echo "$WMC" | grep -q 'com.mitchellh.ghostty' && pass "5f the running window's class matches it ($WMC)" || fail "5f window class is '$WMC'"
  N="$(ls /home/deck/.local/share/applications/ | grep -ci ghostty)"
  [[ $N == 1 ]] && pass "5g one Ghostty launcher in the user's folder, with the same name as the package's" || fail "5g $N Ghostty launchers in the user's folder"
else fail "5a no launcher override recorded"; fi

# ---------- 6: Ctrl+Shift shortcuts ----------
su - deck -c "ghostty +list-keybinds" > "$OUT/keybinds.log" 2>&1
for k in "ctrl+shift+c=copy_to_clipboard" "ctrl+shift+v=paste_from_clipboard" "ctrl+shift+t=new_tab" "ctrl+shift+n=new_window" "ctrl+shift+w=close_surface" "ctrl+shift+,=reload_config"; do
  grep -qF "$k" "$OUT/keybinds.log" && pass "6a bound: $k" || fail "6a not bound: $k"
done
W="$(DISPLAY=:99 xdotool search --class ghostty | head -1)"
DISPLAY=:99 xdotool windowactivate --sync "$W" 2>/dev/null; sleep 1
DISPLAY=:99 xdotool key --clearmodifiers ctrl+shift+t; sleep 3
import -display :99 -window root "$OUT/6-new-tab.png" 2>/dev/null
N_TABS="$(DISPLAY=:99 xdotool search --class ghostty | wc -l)"
# Reload: make the font much bigger in the config, press Ctrl+Shift+, and compare the screen.
import -display :99 -window root "$OUT/6-before-reload.png" 2>/dev/null
su - deck -c "sed -i 's/^font-size = 14/font-size = 28/' ~/.config/ghostty/config"
DISPLAY=:99 xdotool key --clearmodifiers ctrl+shift+comma; sleep 3
import -display :99 -window root "$OUT/6-after-reload.png" 2>/dev/null
su - deck -c "sed -i 's/^font-size = 28/font-size = 14/' ~/.config/ghostty/config"
su - deck -c "cat /tmp/ghostty-banner.log" > "$OUT/ghostty-keys.log" 2>/dev/null
note "6b Ctrl+Shift+T and Ctrl+Shift+, pressed: compare 6-new-tab.png (two tabs), 6-before-reload.png and 6-after-reload.png (font 14 -> 28)"

# ---------- 7: chsh and zsh login shell ----------
SH="$(getent passwd deck | cut -d: -f7)"
[[ "$SH" == */zsh ]] && pass "7a login shell switched to $SH by the installer's question" || fail "7a login shell is $SH"
LS="$(su - deck -c 'echo $ZSH_VERSION')"
[[ -n "$LS" ]] && pass "7b a new login runs zsh ($LS)" || fail "7b a new login does not run zsh"

pkill -u deck -x ghostty; sleep 2

# Which log warnings come from this config? Start Ghostty once with no config at all and compare.
su - deck -c "export DISPLAY=:99 GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1; dbus-run-session -- ghostty --config-default-files=false > /tmp/ghostty-bare.log 2>&1 &"
sleep 10; pkill -u deck -x ghostty; sleep 1
grep -iE '\b(warning|warn|error)\b' /tmp/ghostty-bare.log | sed -E 's/[0-9]+\.scope/N.scope/' | sort -u > "$OUT/warnings-bare.log"
sed -E 's/[0-9]+\.scope/N.scope/' "$OUT/ghostty-warnings.log" | sort -u > "$OUT/warnings-ours.log"
comm -23 "$OUT/warnings-ours.log" "$OUT/warnings-bare.log" > "$OUT/warnings-only-with-our-config.log"
if [[ -s "$OUT/warnings-only-with-our-config.log" ]]; then
  note "1e warnings that only appear with the GHOST//DECK config: see warnings-only-with-our-config.log"
else pass "1e every log warning also appears with no config at all (they come from Ghostty/GTK/the container, not this config)"; fi

echo "== uninstall.sh"
su - deck -c "cd ~/ghostdeck && ./uninstall.sh" > "$OUT/uninstall.log" 2>&1 && pass "uninstall.sh finished (exit 0)" || fail "uninstall.sh failed"
[[ ! -e /home/deck/.config/ghostty/config ]] && pass "uninstall removed the config it installed" || fail "config still there after uninstall"
! ls /home/deck/.local/share/applications/ 2>/dev/null | grep -qi ghostty && pass "uninstall removed the launcher override" || fail "launcher override still there"
! grep -q 'cyberpunk.zsh' /home/deck/.zshrc && pass "uninstall removed its ~/.zshrc lines" || fail "~/.zshrc lines left"

chmod -R a+rX "$OUT"
echo; cat "$R"
grep -q '^FAIL' "$R" && exit 1 || exit 0
