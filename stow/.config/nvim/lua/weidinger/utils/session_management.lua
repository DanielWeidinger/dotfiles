local M = {}
M.setup = function()
    require("session_manager").setup({
        autoload_mode = require("session_manager.config").AutoloadMode.Disabled, -- Define what to do when Neovim is started without arguments. Possible values: Disabled, CurrentDir, LastSession
        autosave_ignore_filetypes = { -- All buffers of these file types will be closed before the session is saved.
            "gitcommit",
            "zsh",
        },
    })

    -- Set Sway window title to "[parent] folder"
    local function set_title()
        if os.getenv("XDG_CURRENT_DESKTOP") ~= "sway" then
            return
        end
        local file_path_split = {}
        for i in string.gmatch(vim.loop.cwd(), "[^/]+") do
            table.insert(file_path_split, i)
        end
        local name = file_path_split[#file_path_split] or "/"
        local parent = file_path_split[#file_path_split - 1]
        vim.opt.title = true
        vim.opt.titlestring = parent and ("[" .. parent .. "] " .. name) or name
    end

    local config_group = vim.api.nvim_create_augroup("SessionGroup", {})
    vim.api.nvim_create_autocmd({ "VimEnter" }, {
        group = config_group,
        callback = set_title,
    })
    vim.api.nvim_create_autocmd({ "User" }, {
        pattern = "SessionLoadPost",
        group = config_group,
        callback = function()
            set_title()

            -- Setup harpoon after session is loaded
            require("weidinger.UI.harpoon")
        end,
    })
end

return M
