if vim.g.straps_org_disabled then return end
require("straps-org.view").attach(0)
require("straps-org").name_other_plugin()
vim.b.undo_ftplugin = (vim.b.undo_ftplugin and vim.b.undo_ftplugin .. " | " or "") .. "call v:lua.require'straps-org.view'.detach(0)"
