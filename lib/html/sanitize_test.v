module html

fn test_html_sanitizer_fast_lookup_preserves_safe_and_strips_unsafe() {
	raw := '<h1>Title</h1><p><a href="https://vlang.io" onclick="evil()">ok</a><a href="javascript:alert(1)">bad</a></p><script>alert(1)</script><pre><code class="language-vlang">fn main() {}</code></pre>'
	sanitized := sanitize(raw)
	assert sanitized.contains('<h1>Title</h1>')
	assert sanitized.contains('href="https://vlang.io"')
	assert !sanitized.contains('onclick')
	assert !sanitized.contains('javascript:')
	assert !sanitized.contains('<script>')
	assert sanitized.contains('language-v ')
}

fn test_html_sanitizer_quote_and_img_protocols() {
	raw := '<blockquote cite="https://vlang.io"><p>Hi</p></blockquote><img src="http://example.com/a.png" onerror="x()"><img src="ftp://bad.example/a.png">'
	sanitized := sanitize(raw)
	assert sanitized.contains('cite="https://vlang.io"')
	assert sanitized.contains('src="http://example.com/a.png"')
	assert !sanitized.contains('onerror')
	assert !sanitized.contains('ftp://')
}

fn test_html_sanitizer_escapes_quotes_in_attributes_and_blocks_child_script_bypass() {
	// Attribute injection via unescaped double-quote in single-quoted attribute
	// (both leaf and parent tags).
	leaf := sanitize('<a title=\'x" onmouseover="alert(1)\'>hi</a>')
	assert !leaf.contains('" onmouseover="'), 'unescaped attribute quote leaked in leaf tag: ${leaf}'

	parent := sanitize('<a title=\'x" onmouseover="alert(1)\'><b>hi</b></a>')
	assert !parent.contains('" onmouseover="'), 'unescaped attribute quote leaked in parent tag: ${parent}'

	// Stripping all disallowed children must not fall back to tag.str() and emit
	// raw unsanitized tag.content (<script>).
	stripped_child := sanitize('<div><script>alert(1)</script></div>')
	assert !stripped_child.contains('<script>'), 'stripped child leaked via tag.str(): ${stripped_child}'

	// <text> element must not dump raw <script> children via tag.content.
	text_bypass := sanitize('<text><script>alert(1)</script></text>')
	assert !text_bypass.contains('<script>'), '<text> dumped unsanitized tag.content: ${text_bypass}'
}
