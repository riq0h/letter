# frozen_string_literal: true

require 'rails_helper'

RSpec.describe StrictHtmlSanitizer do
  delegate :sanitize, to: :described_class

  it 'removes scripts, event handlers and images' do
    html = '<p onclick="alert(1)">hi<img src="x" onerror="alert(2)"><script>alert(3)</script>' \
           '<svg onload="alert(4)"><a href="https://a.example/">x</a></svg><iframe src="https://a.example/"></iframe></p>'

    expect(sanitize(html)).to eq('<p>hi</p>')
  end

  it 'turns a link with an unsupported target into text' do
    expect(sanitize('<a href="javascript:alert(1)">one</a> <a href="/relative">two</a> <a>three</a>')).to eq('one two three')
  end

  it 'keeps links with the other schemes that Mastodon keeps' do
    hrefs = %w[gemini://capsule.example/log.gmi magnet:?xt=urn:btih:c12fe1c06bba254a9dc9f519b335aa7c1367a88a&dn=notes
               xmpp:mika@chat.example ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi/ GEMINI://capsule.example/]

    hrefs.each do |href|
      link = Nokogiri::HTML5.fragment(sanitize(%(<a href="#{CGI.escapeHTML(href)}" onclick="alert(1)">x</a>))).at_css('a')

      expect(link.to_h).to eq('href' => href, 'rel' => 'nofollow noopener', 'target' => '_blank')
    end
  end

  it 'turns links with any other scheme into text' do
    hrefs = ['javascript:alert(1)', ' JavaScript:alert(1)', "java\tscript:alert(1)", 'data:text/html,<script>alert(1)</script>',
             'vbscript:msgbox(1)', 'file:///etc/hosts', 'mailto:mika@remote.example', 'tel:0000', 'gemini:', 'xmagnet:?xt=1',
             'javascript://gemini:%0aalert(1)', '//gemini:x']

    hrefs.each do |href|
      expect(sanitize(%(<a href="#{CGI.escapeHTML(href)}">x</a>))).to eq('x')
    end
  end

  it 'drops style and classes that are not on the allow-list' do
    html = '<span class="fixed inset-0 invisible text-4xl" style="color:red" title="t">x</span>'

    expect(sanitize(html)).to eq('<span class="invisible">x</span>')
  end

  it 'keeps mentions, hashtags and shortened links' do
    html = '<p><span class="h-card" translate="no"><a href="https://remote.example/@alice" class="u-url mention">@<span>alice</span></a></span> ' \
           '<a href="https://remote.example/tags/cats" class="mention hashtag" rel="tag">#<span>cats</span></a> ' \
           '<a href="https://news.example/a/long/path"><span class="invisible">https://</span>' \
           '<span class="ellipsis">news.example/a/lo</span><span class="invisible">ng/path</span></a></p>'

    expect(sanitize(html)).to eq(
      '<p><span class="h-card" translate="no"><a href="https://remote.example/@alice" class="u-url mention" ' \
      'rel="nofollow noopener" target="_blank">@<span>alice</span></a></span> ' \
      '<a href="https://remote.example/tags/cats" class="mention hashtag" rel="tag nofollow noopener" target="_blank">#<span>cats</span></a> ' \
      '<a href="https://news.example/a/long/path" rel="nofollow noopener" target="_blank"><span class="invisible">https://</span>' \
      '<span class="ellipsis">news.example/a/lo</span><span class="invisible">ng/path</span></a></p>'
    )
  end

  it 'keeps the quote fallback, ruby text and basic formatting' do
    html = '<p class="quote-inline">RE: <a href="https://remote.example/1">link</a></p>' \
           '<p lang="ja"><ruby>漢字<rp>(</rp><rt>かんじ</rt><rp>)</rp></ruby> <b>b</b><del>d</del><code>c</code></p>' \
           '<ol start="3" reversed><li value="2">item</li></ol>'
    fragment = Nokogiri::HTML5.fragment(sanitize(html))

    expect(fragment.at_css('p.quote-inline a')['href']).to eq('https://remote.example/1')
    expect(fragment.at_css('p[lang="ja"] ruby rt').text).to eq('かんじ')
    expect(fragment.css('b, del, code').size).to eq(3)
    expect(fragment.at_css('ol[start="3"][reversed] li')['value']).to eq('2')
  end

  it 'turns a custom emoji image back into its shortcode' do
    html = '<p>hi <img src="https://remote.example/blobcat.png" alt=":blobcat:" class="custom-emoji"> ' \
           '<img src="https://remote.example/photo.png" alt="a photo"></p>'

    expect(sanitize(html)).to eq('<p>hi :blobcat: </p>')
  end

  it 'turns headings into bold paragraphs and unwraps other elements' do
    expect(sanitize('<h1 class="x">Title</h1><div>one</div><div>two</div>')).to eq('<p><strong>Title</strong></p> one  two ')
  end

  describe 'math' do
    let(:markup) { '<mrow><msup><mi>x</mi><mi>n</mi></msup><mo>+</mo><mi>y</mi></mrow>' }

    def math(annotations, attributes = '')
      "<math#{attributes}><semantics>#{markup}#{annotations}</semantics></math>"
    end

    it 'shows the TeX annotation between dollar signs' do
      html = "<p>so #{math('<annotation encoding="application/x-tex">x^n+y</annotation>')} holds</p>"

      expect(sanitize(html)).to eq('<p>so $x^n+y$ holds</p>')
    end

    it 'shows a block of math between double dollar signs' do
      expect(sanitize(math('<annotation encoding="application/x-tex">x^n+y</annotation>', ' display="block"'))).to eq('$$x^n+y$$')
    end

    it 'shows the plain text annotation as it is when there is no TeX' do
      expect(sanitize(math('<annotation encoding="text/plain">x^n + y</annotation>'))).to eq('x^n + y')
    end

    it 'prefers TeX to plain text' do
      annotations = '<annotation encoding="text/plain">sqrt(x)</annotation><annotation encoding="application/x-tex">\sqrt x</annotation>'

      expect(sanitize(math(annotations))).to eq('$\sqrt x$')
    end

    it 'removes math that has no annotation to show' do
      ['<math><mi>x</mi></math>', math(''), math('<annotation>x</annotation>'), math('<annotation class="tex">x</annotation>'),
       math('<annotation encoding="image/svg+xml">x</annotation>'),
       '<math><mrow><annotation encoding="application/x-tex">x</annotation></mrow></math>'].each do |html|
        expect(sanitize("<p>before #{html}after</p>")).to eq('<p>before after</p>'), html
      end
    end

    it 'looks only at the outermost math' do
      inner = math('<annotation encoding="application/x-tex">inner</annotation>')
      outer = "<math><semantics>#{inner}<annotation encoding=\"application/x-tex\">outer</annotation></semantics></math>"

      expect(sanitize("<p>a #{outer} b</p>")).to eq('<p>a $outer$ b</p>')
      expect(sanitize("<p>a <math><mrow>#{inner}</mrow></math> b</p>")).to eq('<p>a  b</p>')
    end

    it 'removes math inside an element removed with its content' do
      html = "<p>a <svg><g>#{math('<annotation encoding="application/x-tex">x</annotation>')}</g></svg> b</p>"

      expect(sanitize(html)).to eq('<p>a  b</p>')
    end

    it 'does not slow down on many formulas deep in nested markup' do
      formulas = '<math><semantics><mi>x</mi><annotation encoding="application/x-tex">x</annotation></semantics></math>' * 10_000
      html = "#{'<span>' * 350}#{formulas}#{'</span>' * 350}"

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      result = sanitize(html)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      expect(result).to eq("#{'<span>' * 350}#{'$x$' * 10_000}#{'</span>' * 350}")
      expect(elapsed).to be < 2
    end

    it 'shows markup written in an annotation as text' do
      annotation = '<annotation encoding="application/x-tex" onclick="alert(1)">a &lt; b <script>alert(2)</script>' \
                   '&lt;img src=x onerror=alert(3)&gt; <a href="javascript:alert(4)" onclick="alert(5)">c</a></annotation>'
      result = sanitize(math(annotation, ' display="block" onclick="alert(6)" href="javascript:alert(7)"'))

      expect(Nokogiri::HTML5.fragment(result).css('*')).to be_empty
      expect(result).to eq('$$a &lt; b alert(2)&lt;img src=x onerror=alert(3)&gt; c$$')
    end

    it 'sanitizes what an annotation lets out of the math' do
      annotation = '<annotation encoding="application/x-tex">x<img src="x" onerror="alert(1)"><p onclick="alert(2)">y' \
                   '<script>alert(3)</script></p></annotation>'
      fragment = Nokogiri::HTML5.fragment(sanitize(math(annotation)))

      expect(fragment.css('*').map(&:name)).to eq(['p'])
      expect(fragment.at_css('p').attribute_nodes).to be_empty
      expect(fragment.text).to eq('$x$y')
    end
  end

  it 'does not let markup in an attribute value escape the attribute' do
    html = %q(<a href="https://a.example/?q=&quot;onmouseover=&quot;alert(1)" class='h-x"><script>'>x</a>)
    fragment = Nokogiri::HTML5.fragment(sanitize(html))

    expect(fragment.css('*').map(&:name)).to eq(['a'])
    expect(fragment.at_css('a').attribute_nodes.map(&:name)).to eq(%w[href rel target])
    expect(fragment.at_css('a')['href']).to eq('https://a.example/?q="onmouseover="alert(1)')
  end

  it 'returns unparsable HTML as text' do
    html = "#{'<span>' * 500}<img src=x onerror=alert(1)>"
    result = sanitize(html)

    expect(Nokogiri::HTML5.fragment(result).css('*')).to be_empty
    expect(result).to start_with('&lt;span&gt;')
  end

  it 'returns an empty string for blank input' do
    expect(sanitize(nil)).to eq('')
    expect(sanitize('')).to eq('')
  end
end
