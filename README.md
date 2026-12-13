<h1 align="center"><img src="assets/quill.png" alt="" width="36" align="absmiddle">quill.nvim</h1>

<p align="center">Inline AI edits for Neovim.</p>

<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="https://raw.githubusercontent.com/juswag/quill.nvim/469e55735640b7254db873a55d04d41cc91272a9/proof/inline/quill-inline.png">
    <img src="https://raw.githubusercontent.com/juswag/quill.nvim/469e55735640b7254db873a55d04d41cc91272a9/proof/inline/quill-inline.gif" width="800" alt="Quill adds two checks for division by zero. Keep the first, refine the second to reject negative counts, then undo both.">
  </picture>
</p>

<p align="center">
  <a href="https://raw.githubusercontent.com/juswag/quill.nvim/469e55735640b7254db873a55d04d41cc91272a9/proof/inline/quill-inline.mp4">MP4 (15s)</a> &nbsp;·&nbsp;
  <a href="demo/README.md">Try offline</a> &nbsp;·&nbsp;
  <a href="doc/quill.txt">Reference</a>
</p>

## Install

With Neovim 0.10+ and [lazy.nvim](https://github.com/folke/lazy.nvim), add this spec to use your [Codex CLI](https://github.com/openai/codex) sign-in.

```lua
{
  "juswag/quill.nvim",
  opts = {
    provider = "codex",
  },
}
```

Quill also supports Claude Code, GitHub Copilot, OpenAI, Anthropic, and local models.

## First edit

Select code and press `<leader>k`. Describe the change, then press <kbd>Enter</kbd> to see the diff in place.

- <kbd>a</kbd> keeps a change. <kbd>r</kbd> skips it.
- <kbd>F</kbd> refines one change and preserves your other decisions.
- <kbd>p</kbd> previews the result. <kbd>q</kbd> returns to review.
- <kbd>A</kbd> keeps all remaining changes.

Quill applies your choices together after the last decision. Press <kbd>u</kbd> to undo them all.

<details>
<summary>More ways to edit</summary>

Use `<leader>k` on the current line, or start on a blank line to generate code. Type `/` in the prompt to browse actions. During review, press <kbd>?</kbd> for all keys or <kbd>q</kbd> to cancel.

| Command | Action |
| --- | --- |
| `:QuillGenerate` | Insert code at the cursor |
| `:QuillFix` | Fix a diagnostic on the current line |
| `:QuillSuggest` | Suggest one improvement to the surrounding code |
| `:QuillRepeat` | Reuse the original instruction from the last successful edit in this buffer |
| `:QuillRetry` | Retry a failed request |
| `:QuillProvider` | Show or switch providers |

</details>

<details>
<summary>Providers and privacy</summary>

Set `provider` to `codex`, `claude_code`, `copilot`, `openai` (default), or `anthropic`. Run `:checkhealth quill` to check your setup.

See [provider setup](doc/quill.txt#L188) or `:help quill-providers` for authentication and local endpoints.

Your provider receives the instruction, selection, file details, relevant diagnostics, and up to 20 lines on each side. Set `context_lines = 0` to omit surrounding lines.
Partial selections still include adjacent text on the same lines.

</details>

[MIT license](LICENSE)
