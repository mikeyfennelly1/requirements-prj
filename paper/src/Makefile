# Build the paper. Run from this directory:  make
#
# main.org --(emacs --batch -l ox-paper.el)--> build/main.tex --(latexmk)--> main.pdf
#
# `build-paper` is provided on PATH by the Nix dev shell (`nix develop .#paper`
# from the repo root). It bakes in ox-paper.el, paper.sty, latexmkrc and a
# fallback refs.bib, so the only required source is main.org. A local refs.bib
# (if present) overrides the baked fallback, hence the wildcard prerequisite.

.PHONY: paper clean

paper: main.pdf

main.pdf: main.org $(wildcard refs.bib)
	build-paper main.org

clean:
	rm -rf build main.pdf main.synctex.gz
