local uri = vim.uri
if type(uri) == "table" and uri.from_buf then
  return { from_buf = uri.from_buf, from_fname = uri.from_fname, to_buf = uri.to_buf, to_fname = uri.to_fname }
end
return { from_buf = vim.uri_from_bufnr, from_fname = vim.uri_from_fname, to_buf = vim.uri_to_bufnr, to_fname = vim.uri_to_fname }
