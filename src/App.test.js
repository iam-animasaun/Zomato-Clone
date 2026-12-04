import { render } from "@testing-library/react";
import App from "./App";

// Smoke test: if any import, component or stylesheet reference is broken,
// rendering the whole app throws and this test fails.
test("renders the app without crashing", () => {
  const { container } = render(<App />);
  expect(container.querySelector(".App")).not.toBeNull();
});
