# Try Quill offline

The demo uses scripted replies. You only need Neovim 0.10 or newer. Open the sample from the repository root.

```sh
QUILL_PROVIDER=mock \
  nvim -u demo/init.lua \
  -i NONE demo/rates.lua
```

## Follow the demo

<p align="center">
  <img src="https://raw.githubusercontent.com/juswag/quill.nvim/469e55735640b7254db873a55d04d41cc91272a9/proof/inline/quill-inline.gif" width="800" alt="Keep the first division check, refine the second to reject negative counts, then undo both fixes in Neovim.">
</p>

This 15-second loop uses real Codex responses. Typing is condensed and the two waits play at 10× speed.

1. Type `3GV9G` to select both functions. Press <kbd>Space</kbd> then <kbd>k</kbd>.
2. Type `Return nil before dividing by zero in both functions` and press <kbd>Enter</kbd>.
3. Press <kbd>a</kbd> to keep the first change. The review moves to the second.
4. Press <kbd>F</kbd>, type `Reject negative counts too`, and press <kbd>Enter</kbd>.
5. Check that `whole == 0` stays in place while `count == 0` becomes `count <= 0`.
6. Press <kbd>A</kbd> to apply both fixes, then <kbd>u</kbd> to undo them together.

For a live request with your own Codex sign-in, run `:QuillProvider codex` before step 1. The response can differ.

## Skip a change

```sh
QUILL_PROVIDER=mock \
  nvim -u demo/init.lua \
  -i NONE demo/sample.lua
```

Select the port parser with `3GV9G`. Press <kbd>Space</kbd> then <kbd>k</kbd>, type `Validate the port and add a doc comment`, and press <kbd>Enter</kbd>.

- Press <kbd>r</kbd> to skip the comment and <kbd>a</kbd> to keep the integer check.
- Press <kbd>F</kbd>, type `Include the valid range`, and press <kbd>Enter</kbd>.
- Press <kbd>p</kbd> to preview both checks without the comment. Press <kbd>q</kbd> to return.
- Press <kbd>a</kbd> to keep the last change, then <kbd>u</kbd> to undo the edit.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="../assets/demo.png">
  <img src="../assets/demo.gif" alt="Offline port example in Neovim showing how to skip, keep, refine, preview and undo changes">
</picture>

## Development

Run `./test.sh` from the repository root with Neovim, Python 3, and curl.
Set `NVIM=/path/to/nvim` to check a different build. Tests use local fixtures.

Run `demo/record.sh` with tmux, asciinema 3, agg, and FFmpeg to record the port example.
See the [architecture diagram](../docs/arch.png) and [Neovim help](../doc/quill.txt) for implementation details.
