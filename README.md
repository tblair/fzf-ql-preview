# fzf-ql-preview

fzf previews using Quick Look and libarchive.

- **Images, PDFs, videos, fonts, Office and iWork documents** and whatever else Quick Look can
  draw, as real pictures in the terminal
- **Archives** listed like a folder: zip, tar, 7z, RAR and more
- **Text and folders** handled too

## Requirements

- A Mac with macOS 14.0 (Sonoma) or later. So far only tested on Apple silicon with macOS 27.
- `bash`, `zsh` or `fish` shell
- [fzf](https://junegunn.github.io/fzf/) installed. 0.76 is the oldest version tested.
- A terminal emulator capable of displaying images. See below for a list of tested terminals.
- Optional: [eza](https://eza.rocks/), [bat](https://github.com/sharkdp/bat), [ripgrep](https://github.com/burntsushi/ripgrep), [fzf-tab](https://github.com/Aloxaf/fzf-tab), [zoxide](https://github.com/ajeetdsouza/zoxide)
    * `eza`: Used for prettier directory listings in previews. Not required, but recommended.
    * `bat`: Used for prettier display of textual files. Not required, but recommended.
    * `ripgrep`: Used to tell text from binary files more accurately, for example with UTF-16 text. Not required, but recommended.
    * `fzf-tab`: In Zsh, sets up `fzf` to handle normal tab completion. If installed, `fzf-ql-preview` adds previews to its completions.
    * `zoxide`: A tool for faster directory navigation to commonly-used directories. If set up, `fzf-ql-preview` adds previews to its `zi` command.

## Install

One of the following:
- Download the [latest release](https://github.com/tblair/fzf-ql-preview/releases/latest) and unzip somewhere in your `$PATH`
- Using mise: `mise use -g "github:tblair/fzf-ql-preview"`
- Build from source (requires Swift 6 or later, from Xcode or its command line tools):
```sh
git clone https://github.com/tblair/fzf-ql-preview && cd fzf-ql-preview
swift build -c release
cp .build/release/fzf-ql-preview <INSTALL_DIR>
```
Note: replace `<INSTALL_DIR>` with the directory you'd like to install to. The directory must be in your `$PATH`.

## Set up

Add one of the following to your shell startup (`.zshrc`, `.bash_profile` or `config.fish`):

| Shell | File | Line |
|---|---|---|
| zsh | `~/.zshrc` | `eval "$(fzf-ql-preview init --zsh)"` |
| bash | `~/.bash_profile` | `eval "$(fzf-ql-preview init --bash)"` |
| fish | `~/.config/fish/config.fish` | `fzf-ql-preview init --fish \| source` |

Note: This init step should happen after `$PATH` setup, `fzf` initialization and any setup of
`FZF_CTRL_T_OPTS`, `FZF_ALT_C_OPTS` or `_ZO_FZF_OPTS` variables.

This only adds previews to an existing `fzf` shell integration. See: [fzf: Shell Integration](https://junegunn.github.io/fzf/shell-integration/)

## Configuration

`fzf-ql-preview` has sensible defaults that will work for most people. If you want to change something, start with:

```sh
mkdir -p ~/.config/fzf-ql-preview
fzf-ql-preview config --default > ~/.config/fzf-ql-preview/config.toml
```

This will give you a config file with all the default values, commented out. To change something, uncomment the specific setting and change the value. Available settings:

| Setting | Default | |
|---|---|---|
| `protocol` | `"auto"` | `"kitty"`, `"sixel"` or `"none"` to override detection |
| `timeout_ms` | `3000` | Give up on a slow file after this long |
| `cache_mb` | `200` | Disk space for thumbnails; `0` keeps none |
| `eager_icloud_previews` | `false` | Download files that are only in iCloud when they are previewed |
| `icloud_timeout_ms` | `15000` | How long a preview waits for such a download |
| `bundles` | `key`, `numbers`, `pages`, `rtfd` | Folders to preview as a single file. The tree view still shows what is inside |
| `fzf.ctrl_t`, `fzf.alt_c`, `fzf.zoxide`, `fzf.fzf_tab` | `true` | Which previews to set up |
| `fzf.tree_key` | `"ctrl-e"` | Switches list and tree; `""` for none |
| `commands.text`, `.directory`, `.directory_tree` | bat and eza, if installed | Your own commands |
| `rules` | | What to do for some file extensions |

In commands, `{}` stands for the path. It is already quoted, so do not add quotes around it. The
first matching rule wins:

```toml
[[rules]]
extensions = ["html"]
render = true                 # draw it instead of showing the source

[[rules]]
extensions = ["parquet"]
command = "some-tool {}"
```

Open a new terminal window after changing the configuration. Running the initialization step again in the same shell does not update the `[fzf]` settings.

## Usage

Open a new shell and press Ctrl-T for files or Alt-C to change folder.
* Ctrl-E switches folders and archives between a list and a tree.
* If you have [zoxide](https://github.com/ajeetdsouza/zoxide), its `zi` list gets the same previews. Set `zoxide = false` under `[fzf]` in your `config.toml` to disable.
* If you use zsh and have [fzf-tab](https://github.com/Aloxaf/fzf-tab) configured, its completions get the same previews. Set `fzf_tab = false` under `[fzf]` in your `config.toml` to disable.
* To troubleshoot issues, run `fzf-ql-preview doctor` to see what is detected and what is missing.

## Terminals

| Terminal | Pictures | Tested |
|---|---|---|
| Ghostty | Kitty graphics | yes, 1.4 |
| Kitty | Kitty graphics | not yet |
| WezTerm | Sixel | yes, 20240203 |
| iTerm2, foot, mlterm, Contour | Sixel | not yet |
| tmux in one of these | Whatever the outer terminal has. For Kitty graphics, tmux needs `set -g allow-passthrough on` | not yet |
| Zellij in a sixel terminal | Sixel | yes, 0.46 in WezTerm |
| Zellij in Ghostty or Kitty | None | yes, 0.46 in Ghostty |
| Terminal and others | None | |

Without pictures, those files show a summary: kind, size and dates. If the detection is wrong for
your terminal, set `protocol` in the config.

## In your own fzf commands

`init` sets a reusable environment variable, `$FZF_QL_PREVIEW_SCRIPT`, that can be used in any `fzf` command:

```sh
fd --type f | fzf --preview 'sh -c "$FZF_QL_PREVIEW_SCRIPT" preview {}' --bind 'resize:refresh-preview'
```

fzf does not redraw a preview when a key changes its layout, which crops pictures. Add
`refresh-preview` to such keys: `--bind 'ctrl-/:change-preview-window(down|hidden|)+refresh-preview'`.

fzf starts a new shell for every preview. If previews feel slow, look for slow commands in
`~/.zshenv`, which runs each time.

## Good to know

- By default, **thumbnails are cached** to make previews quick.
   * Pictures of the files you preview are kept in `~/Library/Caches/fzf-ql-preview`, readable only by you. This can include sensitive documents.
   * You can delete them with `fzf-ql-preview cache clear`.
   * If you wish to disable caching entirely, set `cache_mb = 0` in your `config.toml`.
- By default, **iCloud files are not downloaded** when previewed.
   * A file that is only in iCloud shows its details instead.
   * If you wish to automatically pull previewed files from iCloud, set `eager_icloud_previews = true` in your `config.toml`. If a download takes longer than `icloud_timeout_ms`, the preview says so and the download continues. Come back to the file to see it.
- **Archives are never unpacked to disk**. Large compressed archives display whatever has been read after `timeout_ms` in the preview.
- **`*.tar.zst` files** require the `zstd` program on systems whose libarchive lacks built-in support.
- If any of the tools called at runtime (`eza`, `bat` or `rg`) are installed with mise, `fzf-ql-preview` will bypass the shims for performance. If you upgrade any of those tools, re-run shell initialization to pick up the latest versions.

## Developing fzf-ql-preview

This project uses [mise](https://mise.jdx.dev) to manage build tasks. After installation, `mise tasks` lists available build tasks.

## License

[MIT](LICENSE). Licenses of included software are in [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).
