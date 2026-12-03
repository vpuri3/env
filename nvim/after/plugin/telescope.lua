--
if vim.g.vscode then
elseif not pcall(require, 'telescope') then
    vim.notify("telescope.nvim is not installed; run :PackerInstall", vim.log.levels.WARN)
else
    if vim.treesitter and vim.treesitter.language then
        if vim.treesitter.language.ft_to_lang == nil and vim.treesitter.language.get_lang ~= nil then
            vim.treesitter.language.ft_to_lang = vim.treesitter.language.get_lang
        end
    end

    require('telescope').setup{
        defaults = {
            initial_mode = "insert",
            file_ignore_patterns = {
                "^.git/",
                "^node_modules/",
                "^dist/",
                "^build/",
                "^target/",
                "^coverage/",
                "^__pycache__/",
                "^.pytest_cache/",
                "^.mypy_cache/",
                "^.ruff_cache/",
                "^.tox/",
                "^.nox/",
                "^.cache/",
                "^.venv/",
                "^venv/",
                "^.next/",
                "^.nuxt/",
                "^.idea/",
                "^.ipynb_checkpoints/",
                "^wandb/",
            },
            vimgrep_arguments = {
                "rg",
                "-L",
                "--hidden",
                "--color=never",
                "--no-heading",
                "--with-filename",
                "--line-number",
                "--column",
                "--smart-case",
                "--glob",
                "!.git/*",
                "--glob",
                "!node_modules/*",
                "--glob",
                "!dist/*",
                "--glob",
                "!build/*",
                "--glob",
                "!target/*",
                "--glob",
                "!coverage/*",
                "--glob",
                "!__pycache__/*",
                "--glob",
                "!.pytest_cache/*",
                "--glob",
                "!.mypy_cache/*",
                "--glob",
                "!.ruff_cache/*",
                "--glob",
                "!.tox/*",
                "--glob",
                "!.nox/*",
                "--glob",
                "!.cache/*",
                "--glob",
                "!.venv/*",
                "--glob",
                "!venv/*",
                "--glob",
                "!.next/*",
                "--glob",
                "!.nuxt/*",
                "--glob",
                "!.idea/*",
            },
            -- No <C-h> (which_key): C-h/j/k/l belong to tmux pane navigation; `?` in normal mode shows the keys.
            mappings = {
                n = {
                    ["q"] = require("telescope.actions").close,
                    ["<Esc><Esc>"] = require("telescope.actions").close,
                },
            }
        },
        preview = {
            treesitter = true,
        },
        pickers = {},
        extensions = {
        }
    }


    local builtin = require('telescope.builtin')

    -- Long-lived worktrees under <cwd>/worktrees/ (branch not lane/*), relative to cwd. agent-lane keeps
    -- /worktrees/ in .git/info/exclude, so git_files and rg skip them; the pickers add them explicitly.
    local function branch_worktrees()
        local cwd = vim.fn.getcwd()
        local lines = vim.fn.systemlist({ "git", "-C", cwd, "worktree", "list", "--porcelain" })
        if vim.v.shell_error ~= 0 then return {} end
        local root, out, dir = cwd .. "/worktrees/", {}, nil
        for _, l in ipairs(lines) do
            if l:sub(1, 9) == "worktree " then
                dir = l:sub(10)
            elseif dir and (l:sub(1, 7) == "branch " or l == "detached") then
                if dir:sub(1, #root) == root and l:sub(1, 23) ~= "branch refs/heads/lane/" then
                    table.insert(out, dir:sub(#cwd + 2))
                end
                dir = nil
            end
        end
        return out
    end

    -- Files of the repo at cwd plus those of its branch worktrees (as worktrees/<name>/<path>).
    local function repo_files_command(worktrees)
        local ls = "git ls-files --cached --others --exclude-standard"
        local cmd = ls
        for _, wt in ipairs(worktrees) do
            local q = vim.fn.shellescape(wt)
            cmd = cmd .. "; git -C " .. q .. " ls-files --cached --others --exclude-standard | sed " ..
                vim.fn.shellescape("s|^|" .. wt .. "/|")
        end
        return { "sh", "-c", cmd }
    end

    vim.keymap.set('n', '<leader>ff', function()
        local opts = {
            show_untracked = true,
            file_ignore_patterns = {
                ".*/legacy/training/exp/",
                "^legacy/training/exp/",
                "legacy/training/exp/",
                ".*/.venv/",
                "^.venv/",
                ".venv/",
                ".*/venv/",
                "^venv/",
                "venv/",
                ".*/wandb/",
                "^wandb/",
                "wandb/",
            },
        }

        local worktrees = branch_worktrees()
        if #worktrees > 0 then
            builtin.find_files(vim.tbl_extend("force", opts, { find_command = repo_files_command(worktrees) }))
            return
        end
        local ok = pcall(builtin.git_files, opts)
        if not ok then
            builtin.find_files(vim.tbl_extend("force", opts, { hidden = true }))
        end
    end, {})
    vim.keymap.set('n', '<leader>fg', builtin.git_files, {})
    vim.keymap.set('n', '<leader>fb', builtin.buffers, {})
    vim.keymap.set('n', '<leader>fh', builtin.commands, {})

    --vim.keymap.set('n', '<leader>fs', builtin.live_grep, {})
    vim.keymap.set('n', '<leader>fs', function()
        local worktrees = branch_worktrees()
        local dirs = #worktrees > 0 and vim.list_extend({ "." }, worktrees) or nil
        builtin.grep_string({ search = vim.fn.input("Grep > "), search_dirs = dirs });
    end)
end
