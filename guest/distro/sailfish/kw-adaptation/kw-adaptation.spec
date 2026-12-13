# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# kw-adaptation: what a Sailfish OS device adaptation gives the image,
# for unkernel (no droid-hal, no libhybris): the ssu board, the user
# session (defaultuser, uid 100000, logged in at boot without a VT),
# the compositor's Qt platform (eglfs on KMS; a placeholder until it has
# a display), the network (connman on eth0) and mce's display policy
# (never blank). build.sh builds it in the Platform SDK, noarch, from
# this spec alone.

Name:       kw-adaptation
Version:    0.11
Release:    1
Summary:    unkernel device adaptation for Sailfish OS
License:    GPLv2+
BuildArch:  noarch
Requires:   ssu
Requires:   connman
Requires:   mce
Requires:   lipstick-jolla-home-qt5
# ohm's audio and resource policy (ohmd fails without its dres module:
# "module dres failed to load but listed in require"): the rule engine,
# the resolver (dres) and the basic rules, as a device adaptation pulls
# them in, and signaling, whose methods dres imports. Not ohm-plugin-
# console, which dres can do without: with dres.ini it would listen on
# 0.0.0.0:3000.
Requires:   ohm-plugin-resolver
Requires:   ohm-plugin-ruleengine
Requires:   ohm-plugin-signaling
Requires:   policy-settings-common
# The graphics for a pixel ratio of 2.0 (below): the Jolla Phone's screen.
Requires:   sailfish-content-graphics-default-z2.0
Requires:   sailfish-content-graphics-closed-z2.0
Requires:   sailfish-device-encryption-unlock-ui-resources-z2.0
Requires:   sailfish-minui-resources-z2.0
Requires:   sailfish-upgrade-ui-resources-z2.0
Requires:   sailfish-upgrade-ui-resources-logo-z2.0
Requires(post): dconf

%description
The device adaptation of Sailfish OS on unkernel: ssu board mapping,
autologin without a VT, the compositor's eglfs (KMS) environment,
connman on eth0, mce's display blanking off and ohm's basic policy.

%prep

%build

%install
# ssu: the board is "unkernel" wherever this package is installed.
install -d %{buildroot}%{_datadir}/ssu/board-mappings.d
cat > %{buildroot}%{_datadir}/ssu/board-mappings.d/05-kw.ini <<'EOF'
[file.exists]
unkernel=/usr/share/kw-adaptation/board

[unkernel]
deviceManufacturer=unkernel
deviceModel=unkernel
prettyModel=unkernel
family=kw
arch-family=aarch64
disabled-repos=adaptation
EOF
install -d %{buildroot}%{_datadir}/kw-adaptation
echo unkernel > %{buildroot}%{_datadir}/kw-adaptation/board

# The compositor (lipstick) on eglfs with the KMS integration, on Mesa
# (llvmpipe): lipstick.service reads /var/lib/environment/compositor/*.conf.
# The session itself is stock Sailfish OS: graphical.target starts
# start-user-session, which logs in the user of UID_MIN (100000,
# defaultuser; the kickstart makes it) with autologin@100000.
# EGL_PLATFORM=drm: the session's environment (50-jolla-ui.conf) has
# EGL_PLATFORM=wayland for the apps, with which Mesa takes eglfs's GBM
# device for a Wayland display and lipstick crashes in eglInitialize; on
# a libhybris device the compositor's own value (hwcomposer) replaces it.
# QT_QPA_EVDEV_MOUSE_PARAMETERS: the pointer is unkernel's tablet
# (kwinput tablet, event2, after the keyboard and the relative mouse),
# which the page drives with absolute positions. udev calls it a mouse,
# and Qt's evdev mouse handler without "abs" takes its raw coordinates for
# relative motion (a small move, a big jump); with abs it scales them to
# the screen. Naming the device also leaves the relative mouse out, so the
# two do not both move the pointer.
install -d %{buildroot}/var/lib/environment/compositor
cat > %{buildroot}/var/lib/environment/compositor/60-kw.conf <<'EOF'
EGL_PLATFORM=drm
QT_QPA_PLATFORM=eglfs
QT_QPA_EVDEV_MOUSE_PARAMETERS=/dev/input/event2:abs
QT_QPA_EGLFS_INTEGRATION=eglfs_kms
QT_QPA_EGLFS_KMS_CONFIG=/etc/kw-adaptation/kms.json
QT_QPA_EGLFS_HIDECURSOR=1
LIPSTICK_OPTIONS=-plugin evdevtouch -plugin evdevkeyboard
QT_QPA_EGLFS_PHYSICAL_WIDTH=70
QT_QPA_EGLFS_PHYSICAL_HEIGHT=146
EOF

# The screen is the Jolla Phone's (the page offers 1080x2260; 6.36 in, about
# 390 ppi: QT_QPA_EGLFS_PHYSICAL_* above, in mm): Silica's pixel ratio 2.0
# with the z2.0 graphics, 540 points across as on the first Jolla. Without
# them lipstick has "No pixel ratio defined" and 1.0.
install -d %{buildroot}%{_sysconfdir}/dconf/db/vendor.d
cat > %{buildroot}%{_sysconfdir}/dconf/db/vendor.d/kw-silica.txt <<'EOF'
[desktop/sailfish/silica]
theme_pixel_ratio=2.0
theme_icon_subdir='z2.0'
EOF
install -d %{buildroot}%{_sysconfdir}/kw-adaptation
cat > %{buildroot}%{_sysconfdir}/kw-adaptation/kms.json <<'EOF'
{
  "device": "/dev/dri/card0",
  "hwcursor": false,
  "pbuffers": true,
  "outputs": [ { "name": "Virtual-1", "mode": "preferred" } ]
}
EOF

# autologin@.service has TTYPath=/dev/tty7, from which pam_systemd takes
# VT 7 for the session, and logind refuses it ("Seat has no VTs but VT
# number not 0": unkernel has no VTs), so the PAM session, the autologin
# and user@100000 fail. No TTY: a session without a VT. A session
# without a TTY has no seat either, unless XDG_SEAT names one: on seat0
# it is the seat's active session, which lipstick needs to show its UI
# (else "could not activate session" and a black screen) and sailjaild
# to know the user apps launch as (else "Invalid user id: 4294967295").
install -d %{buildroot}%{_unitdir}/autologin@.service.d
cat > %{buildroot}%{_unitdir}/autologin@.service.d/60-kw-novt.conf <<'EOF'
[Service]
TTYPath=
Environment=XDG_SEAT=seat0
EOF

# lipstick (Type=notify) has a minute to start; on the emulated CPU with
# llvmpipe it takes about 100 s, and systemd kills it and starts it again,
# for ever. Five minutes.
install -d %{buildroot}%{_userunitdir}/lipstick.service.d
cat > %{buildroot}%{_userunitdir}/lipstick.service.d/60-kw-timeout.conf <<'EOF'
[Service]
TimeoutStartSec=5min
EOF

# connman: eth0 by DHCP. Sailfish OS's connman keeps its state under
# StorageRoot (main.conf: /home/.system/var/lib), and there its Wired
# technology starts powered off: eth0 stays down and the device offline.
# Its settings with Wired on (the directory 0700, as connman makes it);
# DHCP on the cable service is its default.
install -d -m 0700 %{buildroot}/home/.system/var/lib/connman
cat > %{buildroot}/home/.system/var/lib/connman/settings <<'EOF'
[global]
OfflineMode=false

[Wired]
Enable=true
Tethering=false
EOF

# Even so, at boot something switches Wired off again ("technology state
# change not notified"; a restart of connman, or Powered set later, keeps
# it on): kw-wired-on powers it once connman is up, and again whenever it
# is off within the first minute.
install -d %{buildroot}%{_libexecdir}
cat > %{buildroot}%{_libexecdir}/kw-wired-on <<'EOF'
#!/bin/sh
# Power connman's Wired technology (eth0), checking every 5 s for a minute.
t=/net/connman/technology/ethernet
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
	if ! dbus-send --system --print-reply --dest=net.connman "$t" net.connman.Technology.GetProperties 2>/dev/null |
		grep -A1 '"Powered"' | grep -q 'boolean true'; then
		dbus-send --system --print-reply --dest=net.connman "$t" net.connman.Technology.SetProperty \
			string:Powered variant:boolean:true >/dev/null 2>&1
	fi
	sleep 5
done
EOF
chmod 755 %{buildroot}%{_libexecdir}/kw-wired-on
install -d %{buildroot}%{_unitdir}/multi-user.target.wants
cat > %{buildroot}%{_unitdir}/kw-wired-on.service <<'EOF'
[Unit]
Description=unkernel: power connman's wired network
After=connman.service
Wants=connman.service

[Service]
Type=simple
ExecStart=%{_libexecdir}/kw-wired-on

[Install]
WantedBy=multi-user.target
EOF
ln -s ../kw-wired-on.service %{buildroot}%{_unitdir}/multi-user.target.wants/kw-wired-on.service

# mce: the display never blanks nor dims on its own, in the key=value
# form of mce's /etc/mce/*.conf: inhibit_blank_mode 3 (stay on) holds only
# while unlocked, and from the lockscreen mce blanks after 10 s anyway, so
# also display_never_blank.
install -d %{buildroot}%{_sysconfdir}/mce
cat > %{buildroot}%{_sysconfdir}/mce/90-kw-display.conf <<'EOF'
/system/osso/dsm/display/inhibit_blank_mode=3
/system/osso/dsm/display/display_never_blank=1
EOF

%post
dconf update || :

%files
%{_datadir}/ssu/board-mappings.d/05-kw.ini
%{_datadir}/kw-adaptation/board
%{_unitdir}/autologin@.service.d/60-kw-novt.conf
%{_userunitdir}/lipstick.service.d/60-kw-timeout.conf
%dir %{_sysconfdir}/kw-adaptation
%config %{_sysconfdir}/kw-adaptation/kms.json
/var/lib/environment/compositor/60-kw.conf
%config %{_sysconfdir}/dconf/db/vendor.d/kw-silica.txt
%dir %attr(0700,root,root) /home/.system/var/lib/connman
%{_libexecdir}/kw-wired-on
%{_unitdir}/kw-wired-on.service
%{_unitdir}/multi-user.target.wants/kw-wired-on.service
%config(noreplace) %attr(0600,root,root) /home/.system/var/lib/connman/settings
%config %{_sysconfdir}/mce/90-kw-display.conf
