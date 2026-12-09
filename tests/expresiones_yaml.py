#!/usr/bin/env python3
"""Every ${{ ... }} in the workflows is still whole once YAML has read the file.

Why: in a plain YAML value, a space followed by # starts a comment. check.yml v1.12.0 had
`format('el PR #{0}', ...)` in an unquoted value: YAML cut it there, GitHub refused to start any
caller's CI («The expression is not closed») and every app's CI failed. This reads each file the way
GitHub does (as YAML) and checks that every expression that opens also closes.

Usage: expresiones_yaml.py FILE...   Exit 0 all whole · 1 an expression is cut · 3 no PyYAML here.
"""
import sys

# Windows consoles are not UTF-8 by default; the messages are Spanish.
sys.stdout.reconfigure(encoding="utf-8")

try:
    import yaml
except ImportError:
    print("Sin PyYAML en esta máquina: no se comprueban las expresiones.")
    sys.exit(3)


def cadenas(nodo, ruta):
    """Every string in the document (keys too), with where it is."""
    if isinstance(nodo, dict):
        for k, v in nodo.items():
            yield from cadenas(k, ruta)
            yield from cadenas(v, f"{ruta}.{k}")
    elif isinstance(nodo, list):
        for i, v in enumerate(nodo):
            yield from cadenas(v, f"{ruta}[{i}]")
    elif isinstance(nodo, str):
        yield ruta, nodo


def cortada(texto):
    """True when some ${{ has no }} after it before the next ${{ (or the end)."""
    i = 0
    while True:
        abre = texto.find("${{", i)
        if abre < 0:
            return False
        cierra = texto.find("}}", abre + 3)
        siguiente = texto.find("${{", abre + 3)
        if cierra < 0 or (0 <= siguiente < cierra):
            return True
        i = cierra + 2


fallos = 0
for fichero in sys.argv[1:]:
    with open(fichero, encoding="utf-8") as f:
        documento = yaml.safe_load(f)
    for ruta, texto in cadenas(documento, ""):
        if cortada(texto):
            fallos += 1
            print(f"✗ {fichero}: {ruta.lstrip('.')}: la expresión no se cierra tras leer el YAML: {texto!r}")
            print("  Un « #» sin comillas empieza un comentario: pon el valor entre comillas dobles.")
sys.exit(1 if fallos else 0)
