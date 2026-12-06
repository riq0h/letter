import { Controller } from '@hotwired/stimulus';

// 選んだ(またはドロップした)画像ファイルを、送信の前にその場で表示する
export default class extends Controller {
  static targets = ['input', 'image', 'container', 'placeholder'];

  show() {
    const file = this.inputTarget.files[0];
    if (!file) return;

    const reader = new FileReader();
    reader.onload = (event) => {
      this.imageTarget.src = event.target.result;
      this.containerTarget.classList.remove('hidden');
      this.placeholderTarget.classList.add('hidden');
      this.dispatch('shown');
    };
    reader.readAsDataURL(file);
  }

  highlight(event) {
    this.accept(event);
    this.element.classList.add('border-gray-500', 'bg-gray-50');
  }

  unhighlight(event) {
    this.accept(event);
    this.element.classList.remove('border-gray-500', 'bg-gray-50');
  }

  drop(event) {
    this.unhighlight(event);

    const files = event.dataTransfer.files;
    if (files.length === 0) return;

    this.inputTarget.files = files;
    this.show();
  }

  // ブラウザがファイルを開いてしまわないようにする
  accept(event) {
    event.preventDefault();
    event.stopPropagation();
  }
}
