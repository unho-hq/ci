#!/usr/bin/env bash
# No tracked text file starts with a UTF-8 BOM or contains stray control characters.
#
# Binary files are skipped, decided per file and never by a list of extensions:
#   - git says so: the file's `diff` attribute is unset (`binary` or `-diff` in .gitattributes);
#   - its content says so: a NUL byte in the first 8000 bytes (git's own rule, the one `git diff`
#     and `git grep -I` use: wav, png, gz, fonts...), or it is not valid UTF-8 (pdf and the like).
# Everything else is text and must have no BOM and no control characters other than tab, LF and CR.
#
# One git ls-files, one git check-attr and one perl for the whole repo: spawning a few processes
# per file took 40-90 s on Windows (Git Bash) in a repo of 150 files.
set -uo pipefail

if ! command -v perl >/dev/null 2>&1; then
  echo "✗ sin-bom necesita perl (viene con git en Windows y en cualquier Linux)"
  exit 2
fi
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "✗ sin-bom tiene que correr dentro de un repo de git"
  exit 2
fi

# check-attr -z prints «path NUL attribute NUL value NUL» for every path it reads.
git ls-files -z | git check-attr -z --stdin diff | perl -e '
  use strict;
  use warnings;
  local $/ = "\0";
  my $mal = 0;
  while (defined(my $f = <STDIN>)) {
    my $atributo = <STDIN>;
    my $valor = <STDIN>;
    last unless defined $valor;
    chomp($f, $valor);
    next if $valor eq "unset";              # .gitattributes says binary
    next if -l $f || !-f _;                 # symlinks, submodules, files deleted in the work tree
    my $fh;
    unless (open($fh, "<:raw", $f)) { print "✗ $f no se puede leer: $!\n"; $mal = 1; next; }
    my $datos = do { local $/; <$fh> };
    close($fh);
    next unless defined $datos && length $datos;
    next if index(substr($datos, 0, 8000), "\0") >= 0;   # binary by content
    my $copia = $datos;
    next unless utf8::decode($copia);       # not UTF-8: not a text file of ours
    if (substr($datos, 0, 3) eq "\xEF\xBB\xBF") {
      print "✗ $f empieza con BOM\n";
      $mal = 1;
    }
    if ($datos =~ /[\x00-\x08\x0B\x0C\x0E-\x1F]/) {
      my $linea = 1 + (substr($datos, 0, $-[0]) =~ tr/\n//);
      printf "✗ %s tiene caracteres de control (el primero, 0x%02X, en la línea %d)\n", $f, ord($&), $linea;
      $mal = 1;
    }
  }
  exit $mal;
'
codigos=("${PIPESTATUS[@]}")
if [ "${codigos[0]}" != 0 ] || [ "${codigos[1]}" != 0 ]; then
  echo "✗ git no pudo listar los ficheros del repo"
  exit 2
fi
exit "${codigos[2]}"
