#!/bin/bash
#
# vim: tabstop=4 shiftwidth=4 softtabstop=4
# -*- sh-basic-offset: 4 -*-
#
# BUILD PIPELINE - APPLICATION BUILD SCRIPT

WORKSPACE="${WORKSPACE:-$PWD}"
if [ ! -d "$WORKSPACE" ]; then
    echo "workspace directory missing" >&2
    exit 1
fi
cd "$WORKSPACE" || exit $?

if ! type which >/dev/null 2>&1; then
    echo "core dependency missing: which" >&2
    exit 1
fi

# Pipeline build parameters
# INPUT_RECIPE=.build_pipe_vars
if [ -n "$INPUT_RECIPE" ]; then
    source "$INPUT_RECIPE"
elif [ -f ".build_pipe_vars" ]; then
    source .build_pipe_vars
fi

# Run Qt build, if configured
if [ -f "/var/tmp/NO_QT_BUILD" ]; then
    NO_QT_BUILD=1
fi
if [ -z "$NO_QT_BUILD" ]; then
    /var/tmp/build_qt5.sh
fi

# Load Qt (custom Qt build if available, standard Qt installation otherwise)
echo "BUILD PIPELINE - APPLICATION BUILD SCRIPT..."
QMAKE=qmake
if [ -f "/etc/profile.d/qt.sh" ]; then
    echo "found Qt env script, sourcing it..."
    cat /etc/profile.d/qt.sh
    source /etc/profile.d/qt.sh
elif [ -d "/usr/lib64/qt5/bin" ]; then
    echo "PATH += /usr/lib64/qt5/bin"
    PATH=$PATH:/usr/lib64/qt5/bin
fi
if [ -n "$QTDIR" ]; then
    echo "QTDIR: $QTDIR"
else
    echo "QTDIR not defined, using Qt installation from distribution" >&2
fi
if ! which qmake >/dev/null 2>&1; then
    echo "qmake missing!" >&2
fi
echo -n "= "
which qmake || exit $?
echo

# CMake projects: configure, build and package with the project's own AppImage script
if [ -f "CMakeLists.txt" ]; then
    echo "BUILD - CMAKE"
    cmake -S . -B build/full \
        -DQSCAN_ENABLE_GSTREAMER="${QSCAN_ENABLE_GSTREAMER:-ON}" \
        -DQSCAN_ENABLE_QPDF="${QSCAN_ENABLE_QPDF:-ON}" \
        -DQSCAN_ENABLE_OPENCV="${QSCAN_ENABLE_OPENCV:-ON}" \
        -DQSCAN_ENABLE_TIFF="${QSCAN_ENABLE_TIFF:-ON}" \
        -DQSCAN_ENABLE_MOBILE_SOURCE="${QSCAN_ENABLE_MOBILE_SOURCE:-OFF}" \
        ${QSCAN_EXTRA_CMAKE_FLAGS:-} || exit $?
    cmake --build build/full -j"$(nproc)" || exit $?
    BUILD_DIR="$WORKSPACE/build/full" \
        bash "$WORKSPACE/scripts/create-appimage.sh" || exit $?
    ls -lAh build/full/QScan-x86_64.AppImage
    tar cf build.tar -C build/full QScan-x86_64.AppImage
    exit 0
fi

# Prepare linuxdeploy tool for creating AppImage
# It should be included in the Docker container, but if not, download it...
linuxdeploy=linuxdeploy-x86_64.AppImage
if ! which $linuxdeploy >/dev/null 2>&1; then
    # Copy (from Docker image) or (try to) download linuxdeploy tool
    echo "getting deploy tool: $linuxdeploy"
    if [ -f "/var/tmp/$linuxdeploy" ]; then
        (cd /usr/local/bin && cp -v /var/tmp/$linuxdeploy . && chmod +x $linuxdeploy)
    else
        # https://github.com/linuxdeploy/linuxdeploy/releases/download/1-alpha-20220822-1/linuxdeploy-x86_64.AppImage
        # https://github.com/linuxdeploy/linuxdeploy-plugin-qt/releases/download/continuous/linuxdeploy-plugin-qt-x86_64.AppImage
        (cd /usr/local/bin && wget -nv https://github.com/linuxdeploy/linuxdeploy/releases/download/continuous/$linuxdeploy && chmod +x $linuxdeploy)
    fi
    # linuxdeploy Qt plugin
    if [ -x "/usr/local/bin/linuxdeploy-plugin-qt-x86_64.AppImage" ]; then
        :
    elif [ -f "/var/tmp/linuxdeploy-plugin-qt-x86_64.AppImage" ]; then
        (cd /usr/local/bin && cp -v /var/tmp/linuxdeploy-plugin-qt-x86_64.AppImage . && chmod +x linuxdeploy-plugin-qt-x86_64.AppImage)
    else
        # https://github.com/linuxdeploy/linuxdeploy/releases/download/1-alpha-20220822-1/linuxdeploy-x86_64.AppImage
        # https://github.com/linuxdeploy/linuxdeploy-plugin-qt/releases/download/continuous/linuxdeploy-plugin-qt-x86_64.AppImage
        (cd /usr/local/bin && wget -nv https://github.com/linuxdeploy/linuxdeploy-plugin-qt/releases/download/continuous/linuxdeploy-plugin-qt-x86_64.AppImage && chmod +x linuxdeploy-plugin-qt-x86_64.AppImage)
    fi
fi
echo -n "= "
which $linuxdeploy
echo

# Install other system dependencies
if [ -n "$INSTALL_DEBIAN" ]; then
    if which apt-get >/dev/null 2>&1; then
        echo "installing Debian packages: $INSTALL_DEBIAN"
        apt-get install -y $INSTALL_DEBIAN || exit $?
        echo
    fi
fi
if [ -n "$INSTALL_FEDORA" ] && (which yum >/dev/null 2>&1); then
    echo "Installing other dependencies: $INSTALL_FEDORA"
    for p in $INSTALL_FEDORA; do

        if [[ $p != */* ]]; then
            echo "Installing: $p"
            yum install -y "$p" || exit $?
        else
            # variant1/variant2
            echo "Installing any of $p..."
            for i in $(echo $p | tr "/" "\n"); do
                echo "Trying to install: $i"
                if yum info "$i" >/dev/null 2>&1; then
                    yum install -y "$i" || exit $?
                    break
                else
                    echo "Optional package not found: $i"
                fi
            done
        fi

    done
fi

# Build application and copy it to AppDir/
pro_file=$(find . -mindepth 1 -maxdepth 1 -name "*.pro")
if [ -n "$pro_file" ]; then
    # Remove optional dependencies
    for p in $DISABLE_PKGCONFIG; do
        echo "Removing PKGCONFIG dependency from pro file: $p"
        sed -i "/PKGCONFIG += $p$/d" "$pro_file"
    done

    # qmake
    echo "BUILD - QMAKE: $pro_file"

    qmake || exit $?
    #qmake CONFIG+=release PREFIX=/usr || exit $?

    mkdir -p ./AppDir
    INSTALL_ROOT=./AppDir make install || exit $?
    # https://docs.appimage.org/
    if [ -f "$icon_file" ]; then
        cp -vf "$icon_file" AppDir/
    fi
    if [ -f "$desktop_file" ]; then
        cp -vf "$desktop_file" AppDir/
    fi
    if [ -f "$font_file" ]; then
        cp -vf "$font_file" AppDir/
    fi

    echo "$pro_file done; bin/:"
    ls -lArth bin
    echo "AppDir/:"
    ls -lArthR AppDir

else
    echo "NO BUILD FILE FOUND"
    exit 1
fi

# Add Qt plugins to be included in bundle - if using manual Qt build
# Without these plugins, the application may fail to start!
if [[ -n "$QTDIR" ]]; then
    echo "adding Qt platform plugins to the bundle"
    mkdir -p ./AppDir/usr/bin/
    cp -var "$QTDIR/plugins/platforms/" AppDir/usr/bin/
    echo
fi

# Run linuxdeploy tool to create AppImage
if (which $linuxdeploy && ls AppDir) >/dev/null 2>&1; then

    # Copy font file
    if [ -n "$font_file" ]; then
        mkdir -p AppDir/usr/lib/fonts
        cp -v "$font_file" AppDir/usr/lib/fonts/
    elif [ -n "$ADD_FONTS" ]; then
        mkdir -p AppDir/usr/lib/fonts
        cp -v res/*.ttf AppDir/usr/lib/fonts/
    fi

    # dlopen(): error loading libfuse.so.2
    export APPIMAGE_EXTRACT_AND_RUN=1

    # Arguments
    args=()
    # A wildcard is used to find the previously built binary
    # The initial workdir must be clean
    if [ -z "$bin_file" ]; then
        bin_file="bin/*"
    fi
    args+=("--executable" $bin_file)
    if [ -n "$desktop_file" ]; then
        desktop_file_name=$(basename "$desktop_file")
        if [ -f "AppDir/$desktop_file_name" ]; then
            args+=("--desktop-file" "AppDir/$desktop_file_name")
        else
            args+=("--desktop-file" $desktop_file)
        fi
    fi
    if [ -n "$icon_file" ]; then
        icon_file_name=$(basename "$icon_file")
        if [ -f "AppDir/$icon_file_name" ]; then
            args+=("--icon-file" "AppDir/$icon_file_name")
        else
            args+=("--icon-file" $icon_file)
        fi
    fi
    if [ "$add_library" = "xcb" ]; then
        add_library=libQt5XcbQpa.so
    fi
    if [ -n "$add_library" ]; then
        # libQt5XcbQpa.so => $QTDIR/lib/libQt5XcbQpa.so
        for i in $add_library; do
            lib=$i
            if ! [ -f "$lib" ]; then
                if [ -f "$QTDIR/lib/$lib" ]; then
                    lib="$QTDIR/lib/$lib"
                elif [ -f "/usr/lib64/$lib" ]; then
                    lib="/usr/lib64/$lib"
                fi
            fi
            args+=("--library" "$lib")
        done
    fi
    # Arguments, continued
    args+=("--appdir" "AppDir")
    args+=("--output" "appimage")
    args+=("--plugin" "qt")
    echo "linuxdeploy arguments: ${args[@]}"
    $linuxdeploy "${args[@]}" || exit $?

    echo "AppDir/:"
    ls -lArthR AppDir

fi

# Create tarball for upload (to keep executable bit)
if [ -z "$TAR_FILES" ]; then
    TAR_FILES="bin/* *.AppImage"
fi
tar cvf build.tar $TAR_FILES

