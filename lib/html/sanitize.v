module html

import encoding.html as ehtml
import maps
import net.html as net_html
import net.urllib
import strings

const allowed_tags = {
	'h1':         true
	'h2':         true
	'h3':         true
	'h4':         true
	'h5':         true
	'h6':         true
	'h7':         true
	'h8':         true
	'br':         true
	'b':          true
	'i':          true
	'strong':     true
	'em':         true
	'a':          true
	'pre':        true
	'code':       true
	'img':        true
	'tt':         true
	'div':        true
	'ins':        true
	'del':        true
	'sup':        true
	'sub':        true
	'p':          true
	'ol':         true
	'ul':         true
	'text':       true
	'table':      true
	'thead':      true
	'tbody':      true
	'tfoot':      true
	'blockquote': true
	'dl':         true
	'dt':         true
	'dd':         true
	'kbd':        true
	'q':          true
	'samp':       true
	'var':        true
	'hr':         true
	'ruby':       true
	'rt':         true
	'rp':         true
	'li':         true
	'tr':         true
	'td':         true
	'th':         true
	's':          true
	'strike':     true
	'summary':    true
	'details':    true
}

const allowed_attributes = {
	'abbr':           true
	'accept':         true
	'accept-charset': true
	'accesskey':      true
	'action':         true
	'align':          true
	'alt':            true
	'axis':           true
	'border':         true
	'class':          true
	'cellpadding':    true
	'cellspacing':    true
	'char':           true
	'charoff':        true
	'charset':        true
	'checked':        true
	'clear':          true
	'cols':           true
	'colspan':        true
	'color':          true
	'compact':        true
	'coords':         true
	'datetime':       true
	'dir':            true
	'disabled':       true
	'enctype':        true
	'for':            true
	'frame':          true
	'headers':        true
	'height':         true
	'hreflang':       true
	'hspace':         true
	'ismap':          true
	'label':          true
	'lang':           true
	'maxlength':      true
	'media':          true
	'method':         true
	'multiple':       true
	'name':           true
	'nohref':         true
	'noshade':        true
	'nowrap':         true
	'open':           true
	'prompt':         true
	'readonly':       true
	'rel':            true
	'rev':            true
	'rows':           true
	'rowspan':        true
	'rules':          true
	'scope':          true
	'selected':       true
	'shape':          true
	'size':           true
	'span':           true
	'start':          true
	'summary':        true
	'tabindex':       true
	'target':         true
	'title':          true
	'type':           true
	'usemap':         true
	'valign':         true
	'value':          true
	'vspace':         true
	'width':          true
	'itemprop':       true
}

pub fn sanitize(text string) string {
	// !!! '<c>' is workaround, parse returns first tag as dom root,
	// !!! so first tag in readme wraps whole content
	dom := net_html.parse('<c>' + text + '</c>')

	mut root := dom.get_root()
	if root == unsafe { nil } {
		return ''
	}

	for i := 0; i < root.children.len; i++ {
		traverse_and_sanitize(&root.children[i])
	}

	unsafe {
		root.children = root.children.filter(it != nil)
	}
	mut out := strings.new_builder(text.len)
	if root.children.len == 0 {
		out.write_string(leading_plain_text(root.content))
	} else {
		leading := leading_plain_text(root.content)
		if leading.len > 0 {
			out.write_string(leading)
		}
		for child in root.children {
			write_sanitized_tag(child, mut out)
		}
	}
	return out.str()
}

fn leading_plain_text(raw string) string {
	idx := raw.index_u8(`<`)
	if idx < 0 {
		return raw
	}
	return raw[..idx]
}

fn write_sanitized_tag(tag &net_html.Tag, mut sb strings.Builder) {
	if tag == unsafe { nil } {
		return
	}
	if tag.name == 'text' && tag.children.len == 0 && tag.attributes.len == 0 {
		sb.write_string(tag.content)
		return
	}
	sb.write_u8(`<`)
	sb.write_string(tag.name)
	for k, v in tag.attributes {
		sb.write_u8(` `)
		sb.write_string(k)
		if v != '' {
			sb.write_string('="')
			sb.write_string(ehtml.escape(v))
			sb.write_u8(`"`)
		}
	}
	if tag.closed && tag.close_type == .in_name {
		sb.write_string('/>')
		return
	}
	sb.write_u8(`>`)
	if tag.content.len > 0 {
		sb.write_string(tag.content)
	}
	for child in tag.children {
		write_sanitized_tag(child, mut sb)
	}
	if !tag.closed || tag.close_type == .new_tag {
		sb.write_string('</${tag.name}>')
	}
}

fn traverse_and_sanitize(tag &&net_html.Tag) {
	if tag.name == 'br' {
		unsafe {
			tag.close_type = .in_name
		}
	}

	// Filter allowed tags
	if !allowed_tags[tag.name] {
		match true {
			tag.name == 'input' && tag.attributes['type'] == 'checkbox' {}
			else {
				println('met ${tag.name} EXTERMINATE')
				unsafe {
					*tag = nil
				}
				return
			}
		}
	}

	// Filter allowed attributes
	unsafe {
		match true {
			// Filter protocols for a with href
			tag.name == 'a' {
				mut attributes := map[string]string{}
				for k, v in tag.attributes {
					if k == 'href' {
						url := urllib.parse(v) or { urllib.URL{} }
						if url.scheme in ['http', 'https', 'mailto', 'github-windows', 'github-mac',
							'x-github-client'] {
							attributes['href'] = v
						}
					} else if allowed_attributes[k] {
						attributes[k] = v
					}
				}
				tag.attributes = attributes.move()
			}
			// Filter protocols for specific tags
			tag.name in ['blockquote', 'del', 'ins', 'q'] {
				mut attributes := map[string]string{}
				for k, v in tag.attributes {
					if k == 'cite' {
						url := urllib.parse(v) or { urllib.URL{} }
						if url.scheme in ['http', 'https'] {
							attributes['cite'] = v
						}
					} else if allowed_attributes[k] {
						attributes[k] = v
					}
				}
				tag.attributes = attributes.move()
			}
			// Filter protocols for img with src
			tag.name == 'img' {
				mut attributes := map[string]string{}
				for k, v in tag.attributes {
					if k in ['src', 'longdesc'] {
						url := urllib.parse(v) or { urllib.URL{} }
						if url.scheme in ['http', 'https'] {
							attributes[k] = v
						}
					} else if allowed_attributes[k] {
						attributes[k] = v
					}
				}
				tag.attributes = attributes.move()
			}
			tag.name in ['pre', 'code'] {
				mut attributes := map[string]string{}
				for k, v in tag.attributes {
					if k == 'class' {
						if tag.class_set.exists('language-vlang') {
							attributes['class'] = 'language-v ' + v
						} else {
							attributes['class'] = v
						}
					} else if allowed_attributes[k] {
						attributes[k] = v
					}
				}
				tag.attributes = attributes.move()
			}
			else {
				tag.attributes = maps.filter(tag.attributes, fn (k string, v string) bool {
					return allowed_attributes[k]
				})
			}
		}
	}
	if tag.children.len > 0 {
		unsafe {
			tag.content = leading_plain_text(tag.content)
		}
	}
	for i := 0; i < tag.children.len; i++ {
		traverse_and_sanitize(&tag.children[i])
	}

	unsafe {
		tag.children = tag.children.filter(it != nil)
	}
}
