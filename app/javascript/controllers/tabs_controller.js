import { Controller } from "@hotwired/stimulus"

// Switches between panels; the chosen tab is remembered per browser.
export default class extends Controller {
  static targets = ["tab", "panel"]
  static values = { storageKey: String, fallbackStorageKey: String }

  connect() {
    let saved
    try {
      saved = localStorage.getItem(this.storageKeyValue)
      if (!saved && this.hasFallbackStorageKeyValue) saved = localStorage.getItem(this.fallbackStorageKeyValue)
    } catch {}
    this.show(this.tabTargets.find((tab) => tab.dataset.tab === saved) || this.tabTargets[0])
  }

  select(event) {
    const tab = event.currentTarget
    this.show(tab)
    try { localStorage.setItem(this.storageKeyValue, tab.dataset.tab) } catch {}
  }

  navigate(event) {
    const tabs = this.tabTargets
    const index = tabs.indexOf(event.target)
    const next = { ArrowLeft: (index + tabs.length - 1) % tabs.length, ArrowRight: (index + 1) % tabs.length,
                   Home: 0, End: tabs.length - 1 }[event.key]
    if (next === undefined) return
    event.preventDefault()
    tabs[next].focus()
    tabs[next].click()
  }

  show(selected) {
    this.tabTargets.forEach((tab) => {
      if (tab.hasAttribute("aria-pressed")) {
        tab.setAttribute("aria-pressed", tab === selected)
      } else {
        tab.setAttribute("aria-selected", tab === selected)
        tab.tabIndex = tab === selected ? 0 : -1
      }
    })
    this.panelTargets.forEach((panel) => { panel.hidden = panel.dataset.tab !== selected.dataset.tab })
  }
}
