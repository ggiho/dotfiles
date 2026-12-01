-- md의 ![](...) 이미지를 버퍼 안에서 인라인 렌더링 (WezTerm은 kitty 프로토콜 비공식 지원).
-- ImageMagick(`magick`)이 필수. tmux는 allow-passthrough on / visual-activity off 필요.
return {
	"3rd/image.nvim",
	build = false, -- luarocks 빌드 불필요 (magick_cli 사용)
	opts = {
		processor = "magick_cli",
		window_overlap_clear_enabled = true, -- telescope/mini.files 같은 float와 겹치면 이미지 숨김
		tmux_show_only_in_active_window = true, -- tmux 윈도우 전환 시 이미지 자동 숨김/표시
	},
}
