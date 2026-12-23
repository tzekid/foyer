const tour = document.querySelector(".tour")
const figures = Array.from(tour.querySelectorAll(".panel"))
const controls = document.createElement("div")
controls.className = "switch"
controls.setAttribute("role", "tablist")
controls.setAttribute("aria-label", "TV screens")

function show(index) {
  figures.forEach((figure, position) => {
    const active = position === index
    const button = controls.children[position]
    button.setAttribute("aria-selected", String(active))
    button.tabIndex = active ? 0 : -1
    figure.hidden = !active
    if (active) figure.querySelector("img").loading = "eager"
  })
}

figures.forEach((figure, index) => {
  const button = document.createElement("button")
  button.type = "button"
  button.textContent = ["Watch", "Films", "Seeking"][index]
  button.id = "show-" + figure.id
  button.setAttribute("role", "tab")
  button.setAttribute("aria-controls", figure.id)
  button.addEventListener("click", () => show(index))
  button.addEventListener("keydown", event => {
    const targets = {ArrowLeft:(index+2)%3, ArrowRight:(index+1)%3, Home:0, End:2}
    if (!Object.hasOwn(targets, event.key)) return
    event.preventDefault()
    const next = targets[event.key]
    show(next)
    controls.children[next].focus()
  })
  controls.append(button)
  figure.setAttribute("role", "tabpanel")
  figure.setAttribute("aria-labelledby", button.id)
})
tour.prepend(controls)
tour.classList.add("interactive")
show(0)
