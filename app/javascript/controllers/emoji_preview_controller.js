import { Controller } from '@hotwired/stimulus';

// 絵文字の登録・編集フォームで、投稿での表示例を、入力中のショートコードと選んだ画像に合わせる
export default class extends Controller {
  static targets = ['shortcode', 'image', 'output'];
  static values = { fallback: String, initial: Boolean };

  connect() {
    if (this.initialValue) this.update();
  }

  update() {
    const shortcode = `:${this.shortcodeTarget.value || this.fallbackValue}:`;
    const source = this.imageTarget.getAttribute('src');

    if (!source) {
      this.outputTarget.textContent = shortcode;
      return;
    }

    const image = document.createElement('img');
    image.src = source;
    image.alt = shortcode;
    image.className = 'inline-block w-4 h-4 object-contain align-text-bottom';
    image.style.margin = '0 2px';
    this.outputTarget.replaceChildren(image);
  }
}
