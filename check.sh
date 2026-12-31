#!/bin/sh
# Builds and runs both checks with the system C compiler. Installs nothing.
set -e
cd "$(dirname "$0")"
out=$(mktemp -d)
cc -std=gnu11 -O3 -ffast-math -ISources/AimCore/include -o "$out/aim" Checks/aim_check.c Sources/AimCore/*.c -lm
cc -std=gnu11 -O2 -ISources/SindenGun/include -o "$out/gun" Checks/gun_check.c -lm -lpthread
"$out/aim"
"$out/gun"
