local job = vim.mpack.decode(io.read("*a"))
for name, value in pairs(job.options) do vim.bo[name] = value end
vim.o.ignorecase, vim.o.smartcase = job.ignorecase, job.smartcase
vim.api.nvim_buf_set_lines(0, 0, -1, false, job.lines)
vim.fn.cursor(1, 1)
io.stdout:write(".")
io.stdout:flush()
local ok, found = pcall(vim.fn.searchpos, job.pattern, "cnW")
io.stdout:write(vim.mpack.encode(ok and found or false))
