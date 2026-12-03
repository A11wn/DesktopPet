#!/bin/zsh
set -eu
cd "${0:A:h}"
/bin/bash Scripts/build-local.sh
/usr/bin/open .build/DesktopPet.app
