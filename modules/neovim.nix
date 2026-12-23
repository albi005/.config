{
  inputs,
  ...
}:
{
  imports = [
    inputs.nvf.nixosModules.default
  ];

  nix.settings = {
    substituters = [ "https://nvf.cachix.org" ];
    trusted-public-keys = [
      "nvf.cachix.org-1:GMQWiUhZ6ux9D5CvFFMwnc2nFrUHTeGaXRlVBXo+naI="
    ];
  };

  environment = {
    variables = {
      # EDITOR = "nvim";
      # VISUAL = "nvim";
    };
  };

  programs = {
    nvf = {
      enable = true;
      enableManpages = true;
      settings = {
        # Example: https://github.com/NotAShelf/nvf/blob/main/configuration.nix
        # Options search: https://notashelf.github.io/nvf/options.html
        # Loading lua configs from `~/.config/nvf/`: https://notashelf.github.io/nvf/index.xhtml#sec-impure-absolute-dir
        vim = {
          viAlias = true;
          vimAlias = true;

          # :help key-notation
          keymaps = [
            {
              key = "<leader>y";
              mode = [ "v" ];
              silent = true;
              action = ''"+y'';
            }
          ];

          lsp = {
            enable = true;
            lightbulb.enable = true; # shows a lightbulb when there are code actions
            trouble.enable = true; # diagnostics, references, telescope results, quickfix and location lists
            otter-nvim.enable = true; # language injection
            nvim-docs-view.enable = true; # :DocsViewToggle # display lsp hover documentation in a side panel

            mappings = {
              codeAction = "<A-CR>";
              format = "<F3>";
              renameSymbol = "<F2>";
            };
          };

          languages = {
            enableFormat = true;
            enableTreesitter = true;
            enableExtraDiagnostics = true;

            nix.enable = true;
            elixir.enable = true;
            ts.enable = true;
          };

          visuals = {
            nvim-scrollbar.enable = true;
            nvim-web-devicons.enable = true; # Nerd Font icons for use by neovim plugins
            fidget-nvim.enable = true; # notifications/status messages

            indent-blankline.enable = true; # indentation lines

            cellular-automaton.enable = true; # :CellularAutomaton make_it_rain
          };

          statusline = {
            lualine = {
              enable = true;
              theme = "catppuccin";

              # https://github.com/NotAShelf/nvf/blob/e48638ae/modules/plugins/statusline/lualine/lualine.nix#L187
              activeSection.b = [
                ''
                  {
                    "filetype",
                    colored = true,
                    icon_only = true,
                    icon = { align = 'left' }
                  }
                ''
                ''
                  {
                    "filename",
                    symbols = {modified = ' ', readonly = ' '},
                    separator = {right = ''},

                    -- Show full path: https://github.com/nvim-lualine/lualine.nvim/issues/271
                    path = 2 -- 0 = just filename, 1 = relative path, 2 = absolute path
                  }
                ''
                ''
                  {
                    "",
                    draw_empty = true,
                    separator = { left = '', right = '' }
                  }
                ''
              ];
            };
          };

          theme = {
            enable = true;
            name = "catppuccin";
            style = "mocha";
            transparent = false;
          };

          autopairs.nvim-autopairs.enable = true;

          autocomplete = {
            blink-cmp.enable = true;
          };

          snippets.luasnip.enable = true;

          filetree = {
            neo-tree = {
              enable = true;
            };
          };

          treesitter.context.enable = true; # sticky context

          binds = {
            whichKey.enable = true;
            cheatsheet.enable = true;
          };

          telescope.enable = true;

          dashboard = {
            alpha.enable = true;
          };

          utility = {
            vim-wakatime.enable = true;
            undotree.enable = true;
          };

          ui = {
            borders.enable = true;
            illuminate.enable = true;
          };

          options = {
            wrap = false;
          };
        };
      };
    };
  };
}
