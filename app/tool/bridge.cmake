find_program(CARGO cargo HINTS "$ENV{CARGO_HOME}/bin" "$ENV{HOME}/.cargo/bin" "$ENV{USERPROFILE}/.cargo/bin")
if(NOT CARGO)
  message(FATAL_ERROR "Install Rust and add cargo to PATH to build the Moye engine")
endif()

set(RUST_ARCH "${CMAKE_SYSTEM_PROCESSOR}")
if(CMAKE_GENERATOR_PLATFORM)
  set(RUST_ARCH "${CMAKE_GENERATOR_PLATFORM}")
endif()
if(RUST_ARCH MATCHES "^(aarch64|arm64|ARM64)$")
  set(RUST_CPU aarch64)
elseif(RUST_ARCH MATCHES "^(x86_64|x64|AMD64|amd64)$")
  set(RUST_CPU x86_64)
else()
  message(FATAL_ERROR "Unsupported Moye architecture: ${RUST_ARCH}")
endif()
if(WIN32)
  set(RUST_TARGET "${RUST_CPU}-pc-windows-msvc")
else()
  set(RUST_TARGET "${RUST_CPU}-unknown-linux-gnu")
endif()

set(RUST_DIR "${CMAKE_BINARY_DIR}/rust")
set(BRIDGE "${RUST_DIR}/${RUST_TARGET}/release/${CMAKE_SHARED_LIBRARY_PREFIX}moye_bridge${CMAKE_SHARED_LIBRARY_SUFFIX}")
add_custom_target(moye_bridge
  COMMAND "${CARGO}" build --locked --release -p moye-bridge --target "${RUST_TARGET}" --target-dir "${RUST_DIR}"
  WORKING_DIRECTORY "${CMAKE_CURRENT_LIST_DIR}/../../engine"
  BYPRODUCTS "${BRIDGE}"
  VERBATIM)
add_dependencies(${BINARY_NAME} moye_bridge)
install(FILES "${BRIDGE}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)

# Resolve the opt-in on each install, even if CMake reused its configuration.
install(CODE "
  set(PDFIUM_TARGET \"${RUST_TARGET}\")
  set(PDFIUM_NAME \"${CMAKE_SHARED_LIBRARY_PREFIX}pdfium${CMAKE_SHARED_LIBRARY_SUFFIX}\")
  set(PDFIUM_DEST \"${CMAKE_INSTALL_PREFIX}\")
  include(\"${CMAKE_CURRENT_LIST_DIR}/install_pdfium.cmake\")
" COMPONENT Runtime)
