import { Controller } from '@hotwired/stimulus';

// 入力したカラーコードの色を、隣の見本に出す。カラーコードとして読めなければ、見本の枠を赤くする
export default class extends Controller {
  static targets = ['input', 'swatch'];

  update() {
    const valid = /^#[0-9a-fA-F]{6}$/.test(this.inputTarget.value);

    this.swatchTarget.style.backgroundColor = valid ? this.inputTarget.value : '#f3f4f6';
    this.swatchTarget.style.borderColor = valid ? '#d1d5db' : '#ef4444';
  }
}
