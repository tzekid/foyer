const stage = document.querySelector(".stage")
const panels = Array.from(stage.querySelectorAll("figure"))
const controls = document.createElement("div")
controls.className = "switch"
controls.setAttribute("role", "tablist")
controls.setAttribute("aria-label", "View Foyer on a device")

function select(index) {
  panels.forEach((panel, i) => {
    const active = index === i
    const button = controls.children[i]
    button.setAttribute("aria-selected", String(active))
    button.tabIndex = active ? 0 : -1
    panel.hidden = !active
    if (active) panel.querySelector("img").loading = "eager"
  })
}

panels.forEach((panel, i) => {
  const button = document.createElement("button")
  button.type = "button"
  button.textContent = panel.dataset.name
  button.id = "show-" + panel.id
  button.setAttribute("role", "tab")
  button.setAttribute("aria-controls", panel.id)
  panel.setAttribute("role", "tabpanel")
  panel.setAttribute("aria-labelledby", button.id)
  button.addEventListener("click", () => select(i))
  button.addEventListener("keydown", event => {
    const count = panels.length
    const index = {
      ArrowRight: (i + 1) % count,
      ArrowLeft: (i + count - 1) % count,
      Home: 0,
      End: count - 1
    }[event.key]
    if (index === undefined) return
    event.preventDefault()
    select(index)
    controls.children[index].focus()
  })
  controls.append(button)
})

stage.before(controls)
select(0)
