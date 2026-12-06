import { Controller } from '@hotwired/stimulus';

// 選択を変えたら、そのフォームを送信する(絞り込みの選択欄)
export default class extends Controller {
  submit() {
    this.element.form.requestSubmit();
  }
}
