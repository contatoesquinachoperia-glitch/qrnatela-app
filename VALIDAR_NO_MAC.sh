#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "Requer macOS com Xcode 27 ou superior." >&2
  exit 1
fi
echo "Xcode:"
xcodebuild -version
echo "Verificando projeto e SDK..."
xcodebuild -list -project QRnaTela.xcodeproj
xcodebuild -showBuildSettings -project QRnaTela.xcodeproj -scheme QRnaTela -configuration Debug >/dev/null
echo "Compilação de verificação sem assinatura; não instala nem publica."
xcodebuild -project QRnaTela.xcodeproj -scheme QRnaTela -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath .build-verificacao CODE_SIGNING_ALLOWED=NO build
echo "Compilação concluída. Próximo passo: assinatura e teste em iPhone físico pelo Xcode."
