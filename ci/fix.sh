for p in dms:dms dux-files:dfiles dux-edit:dedit dux-calendar:dcal dux-greeter:dms-greeter; do
  f=${p%:*}/PKGBUILD
  sed -i "/go mod download/a\\
  # KaOS duktape is not linked against libm, so load libm at program start\\
  printf 'package main\\\\n\\\\n//go:cgo_import_dynamic _ _ \"libm.so.6\"\\\\n' > cmd/${p#*:}/kaos_libm.go
" $f
  sed -i 's/^pkgrel=.*/pkgrel=2/' $f
done
