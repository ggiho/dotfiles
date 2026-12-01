-- fff: fast fuzzy file finder / live grep (Rust binary). Trial alongside telescope,
-- so keys sit next to telescope's <leader>ff/fg as <leader>fF/fG.
return {
	"dmtrKovalenko/fff",
	build = function()
		-- downloads a prebuilt binary or falls back to cargo build
		require("fff.download").download_or_build_binary()
	end,
	lazy = false, -- the plugin lazy-initialises itself
	opts = {},
	keys = {
		{
			"<leader>fF",
			function()
				require("fff").find_files()
			end,
			desc = "fff: find files",
		},
		{
			"<leader>fG",
			function()
				require("fff").live_grep()
			end,
			desc = "fff: live grep",
		},
		{
			"<leader>fR",
			function()
				local root = vim.fs.root(0, ".git")
				if not root then
					vim.notify("Not in a git repository", vim.log.levels.WARN)
					return
				end
				require("fff").find_files_in_dir(root)
			end,
			desc = "fff: find files in git root",
		},
		{
			"<leader>fN",
			function()
				require("fff").find_files_in_dir(vim.fn.stdpath("config"))
			end,
			desc = "fff: find nvim config files",
		},
	},
}
