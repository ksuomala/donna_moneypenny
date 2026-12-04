import { Controller } from "@hotwired/stimulus"

// One dialog for every transaction row: a row's button opens it for that transaction.
export default class extends Controller {
  static targets = ["dialog", "transaction", "category", "summary"]

  open({ params }) {
    this.transactionTarget.value = params.transaction
    this.categoryTarget.value = params.category ?? ""
    this.summaryTarget.textContent = params.summary
    this.dialogTarget.showModal()
  }

  close() {
    this.dialogTarget.close()
  }
}
