cmake_minimum_required(VERSION 3.21)
project(ImpactLab VERSION 0.1.0 LANGUAGES CXX)

if(APPLE)
    set(IMPACT_QT_DEFAULT OFF)
else()
    set(IMPACT_QT_DEFAULT ON)
endif()
option(IMPACT_BUILD_GUI "Build the legacy Qt desktop application" ${IMPACT_QT_DEFAULT})
option(IMPACT_BUILD_TESTS "Build numerical and integration tests" ON)
option(IMPACT_SANITIZE "Enable address and undefined behavior sanitizers" OFF)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

add_library(impact
    src/eos.cpp src/gravity.cpp src/simulation.cpp src/scenario.cpp src/io.cpp)
add_library(Impact::impact ALIAS impact)
find_package(Threads REQUIRED)
target_link_libraries(impact PRIVATE Threads::Threads)
target_include_directories(impact PUBLIC
    $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
    $<INSTALL_INTERFACE:include>)
target_compile_features(impact PUBLIC cxx_std_20)
target_compile_definitions(impact PUBLIC IMPACT_VERSION="${PROJECT_VERSION}")
if(MSVC)
    target_compile_options(impact PRIVATE /W4)
else()
    target_compile_options(impact PRIVATE -Wall -Wextra -Wpedantic)
endif()
if(IMPACT_SANITIZE AND NOT MSVC)
    target_compile_options(impact PUBLIC -fsanitize=address,undefined -fno-omit-frame-pointer)
    target_link_options(impact PUBLIC -fsanitize=address,undefined)
endif()

add_executable(impact-cli app/cli.cpp)
target_link_libraries(impact-cli PRIVATE Impact::impact)

if(IMPACT_BUILD_GUI)
    # Homebrew's globally linked Qt5 CMake files can resolve mkspecs against the
    # wrong prefix. Prefer an intact keg when the caller has not chosen Qt.
    if(APPLE AND NOT CMAKE_PREFIX_PATH AND NOT QT_DIR)
        foreach(qt_prefix /opt/homebrew/opt/qt /opt/homebrew/opt/qt@5 /usr/local/opt/qt /usr/local/opt/qt@5)
            if(EXISTS "${qt_prefix}/lib/cmake")
                list(APPEND CMAKE_PREFIX_PATH "${qt_prefix}")
            endif()
        endforeach()
    endif()
    find_package(QT NAMES Qt6 Qt5 REQUIRED COMPONENTS Widgets)
    find_package(Qt${QT_VERSION_MAJOR} REQUIRED COMPONENTS Widgets)
    if(QT_VERSION_MAJOR EQUAL 6)
        find_package(Qt6 REQUIRED COMPONENTS OpenGLWidgets)
    endif()
    find_package(Threads REQUIRED)
    add_executable(impact-lab MACOSX_BUNDLE app/main.cpp app/window.cpp app/viewport.cpp)
    target_link_libraries(impact-lab PRIVATE Impact::impact Qt${QT_VERSION_MAJOR}::Widgets Threads::Threads)
    if(QT_VERSION_MAJOR EQUAL 6)
        target_link_libraries(impact-lab PRIVATE Qt6::OpenGLWidgets)
    endif()
    set_target_properties(impact-lab PROPERTIES
        MACOSX_BUNDLE_BUNDLE_NAME "Impact Lab"
        MACOSX_BUNDLE_GUI_IDENTIFIER "org.impactlab.desktop"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}")
    install(TARGETS impact-lab BUNDLE DESTINATION . RUNTIME DESTINATION bin)
endif()

if(IMPACT_BUILD_TESTS)
    enable_testing()
    add_executable(impact-tests tests/tests.cpp)
    target_link_libraries(impact-tests PRIVATE Impact::impact)
    add_test(NAME numerical-validation COMMAND impact-tests)
    add_test(NAME cli-workflow COMMAND ${CMAKE_COMMAND}
        -DCLI=$<TARGET_FILE:impact-cli> -DROOT=${CMAKE_CURRENT_BINARY_DIR}/cli-test
        -P ${CMAKE_CURRENT_SOURCE_DIR}/tests/cli.cmake)
    find_package(Python3 QUIET COMPONENTS Interpreter)
    if(Python3_Interpreter_FOUND)
        add_test(NAME export-consistency COMMAND ${Python3_EXECUTABLE}
            ${CMAKE_CURRENT_SOURCE_DIR}/tests/check_exports.py $<TARGET_FILE:impact-cli>)
    endif()
endif()

include(GNUInstallDirs)
include(CMakePackageConfigHelpers)
install(TARGETS impact impact-cli EXPORT ImpactTargets
    ARCHIVE DESTINATION ${CMAKE_INSTALL_LIBDIR}
    LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR}
    RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(DIRECTORY include/ DESTINATION ${CMAKE_INSTALL_INCLUDEDIR})
install(EXPORT ImpactTargets NAMESPACE Impact:: DESTINATION ${CMAKE_INSTALL_LIBDIR}/cmake/Impact)
configure_package_config_file(cmake/ImpactConfig.cmake.in
    ${CMAKE_CURRENT_BINARY_DIR}/ImpactConfig.cmake
    INSTALL_DESTINATION ${CMAKE_INSTALL_LIBDIR}/cmake/Impact)
write_basic_package_version_file(${CMAKE_CURRENT_BINARY_DIR}/ImpactConfigVersion.cmake
    COMPATIBILITY SameMajorVersion)
install(FILES ${CMAKE_CURRENT_BINARY_DIR}/ImpactConfig.cmake
    ${CMAKE_CURRENT_BINARY_DIR}/ImpactConfigVersion.cmake DESTINATION ${CMAKE_INSTALL_LIBDIR}/cmake/Impact)

foreach(target impact-cli impact-lab impact-tests)
    if(TARGET ${target})
        if(MSVC)
            target_compile_options(${target} PRIVATE /W4 /utf-8)
        else()
            target_compile_options(${target} PRIVATE -Wall -Wextra -Wpedantic)
        endif()
    endif()
endforeach()
