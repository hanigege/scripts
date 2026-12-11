#!/bin/sh
# This script was generated using Makeself 2.7.2
# The license covering this archive and its contents, if any, is wholly independent of the Makeself license (GPL)

ORIG_UMASK=`umask`
if test "n" = n; then
    umask 077
fi

CRCsum="2458677421"
MD5="259f889e3b3b048e45fb22db121faf40"
SHA="8b97af2bdc6f84253ea5e0d51de04814f1d02a8a45e319c215e63953f1f2479c"
SIGNATURE=""
TMPROOT=${TMPDIR:=/tmp}
USER_PWD="$PWD"
export USER_PWD
ARCHIVE_DIR=`dirname "$0"`
export ARCHIVE_DIR
ARCHIVE_NAME=`basename "$0"`
export ARCHIVE_NAME

label="Docker config installer"
script="./install.sh"
scriptargs=""
cleanup_script=""
licensetxt=""
helpheader=""
preextract=""
targetdir="docker"
filesizes="8392"
totalsize="8392"
keep="n"
nooverwrite="n"
quiet="n"
accept="n"
nodiskspace="n"
export_conf="n"
decrypt_cmd=""
skip="770"

print_cmd_arg=""
if type printf > /dev/null; then
    print_cmd="printf"
elif test -x /usr/ucb/echo; then
    print_cmd="/usr/ucb/echo"
else
    print_cmd="echo"
fi

if test -d /usr/xpg4/bin; then
    PATH=/usr/xpg4/bin:$PATH
    export PATH
fi

if test -d /usr/sfw/bin; then
    PATH=$PATH:/usr/sfw/bin
    export PATH
fi

unset CDPATH

MS_Printf()
{
    $print_cmd $print_cmd_arg "$1"
}

MS_PrintLicense()
{
  PAGER=${PAGER:=more}
  if test x"$licensetxt" != x; then
    PAGER_PATH=`exec <&- 2>&-; which $PAGER || command -v $PAGER || type $PAGER`
    if test -x "$PAGER_PATH" && test x"$accept" != xy; then
      if ! echo "$licensetxt" | $PAGER -e; then
        echo "$licensetxt" | $PAGER
      fi
    else
      echo "$licensetxt"
    fi
    if test x"$accept" != xy; then
      while true
      do
        MS_Printf "Please type y to accept, n otherwise: "
        read yn
        if test x"$yn" = xn; then
          keep=n
          eval $finish; exit 1
          break;
        elif test x"$yn" = xy; then
          break;
        fi
      done
    fi
  fi
}

MS_diskspace()
{
    (
    df -k "$1" | tail -1 | awk '{ if ($4 ~ /%/) {print $3} else {print $4} }'
    )
}

MS_dd()
{
    blocks=`expr $3 / 1024`
    bytes=`expr $3 % 1024`
    # Test for ibs, obs and conv feature
    if dd if=/dev/zero of=/dev/null count=1 ibs=512 obs=512 conv=sync 2> /dev/null; then
        iflag=""
        # Test for fullblock feature
        if dd if=/dev/zero of=/dev/null count=1 iflag=fullblock 2> /dev/null; then
            iflag="iflag=fullblock"
        fi
        dd if="$1" ibs=$2 skip=1 obs=1024 conv=sync 2> /dev/null | \
        { test $blocks -gt 0 && dd ibs=1024 obs=1024 count=$blocks $iflag ; \
          test $bytes  -gt 0 && dd ibs=1 obs=1024 count=$bytes ; } 2> /dev/null
    else
        dd if="$1" bs=$2 skip=1 2> /dev/null
    fi
}

MS_dd_Progress()
{
    if test x"$noprogress" = xy; then
        MS_dd "$@"
        return $?
    fi
    file="$1"
    offset=$2
    length=$3
    pos=0
    bsize=4194304
    while test $bsize -gt $length; do
        bsize=`expr $bsize / 4`
    done
    blocks=`expr $length / $bsize`
    bytes=`expr $length % $bsize`
    (
        dd ibs=$offset skip=1 count=1 2>/dev/null
        pos=`expr $pos \+ $bsize`
        MS_Printf "     0%% " 1>&2
        if test $blocks -gt 0; then
            while test $pos -le $length; do
                dd bs=$bsize count=1 2>/dev/null
                pcent=`expr $length / 100`
                pcent=`expr $pos / $pcent`
                if test $pcent -lt 100; then
                    MS_Printf "\b\b\b\b\b\b\b" 1>&2
                    if test $pcent -lt 10; then
                        MS_Printf "    $pcent%% " 1>&2
                    else
                        MS_Printf "   $pcent%% " 1>&2
                    fi
                fi
                pos=`expr $pos \+ $bsize`
            done
        fi
        if test $bytes -gt 0; then
            dd bs=$bytes count=1 2>/dev/null
        fi
        MS_Printf "\b\b\b\b\b\b\b" 1>&2
        MS_Printf " 100%%  " 1>&2
    ) < "$file"
}

MS_Help()
{
    cat << EOH >&2
Makeself version 2.7.2
 1) Getting help or info about $0 :
  $0 --help   Print this message
  $0 --info   Print embedded info : title, default target directory, embedded script ...
  $0 --lsm    Print embedded lsm entry (or no LSM)
  $0 --list   Print the list of files in the archive
  $0 --check  Checks integrity of the archive
  $0 --verify-sig key Verify signature against a provided key id
  $0 --show-preextract Print pre-extraction script

 2) Running $0 :
  $0 [options] [--] [additional arguments to embedded script]
  with following options (in that order)
  --confirm             Ask before running embedded script
  --quiet               Do not print anything except error messages
  --accept              Accept the license
  --noexec              Do not run embedded script (implies --noexec-cleanup)
  --noexec-cleanup      Do not run embedded cleanup script
  --keep                Do not erase target directory after running
                        the embedded script
  --noprogress          Do not show the progress during the decompression
  --nox11               Do not spawn an xterm
  --nochown             Do not give the target folder to the current user
  --chown               Give the target folder to the current user recursively
  --nodiskspace         Do not check for available disk space
  --target dir          Extract directly to a target directory (absolute or relative)
                        This directory may undergo recursive chown (see --nochown).
  --tar arg1 [arg2 ...] Access the contents of the archive through the tar command
  --ssl-pass-src src    Use the given src as the source of password to decrypt the data
                        using OpenSSL. See "PASS PHRASE ARGUMENTS" in man openssl.
                        Default is to prompt the user to enter decryption password
                        on the current terminal.
  --cleanup-args args   Arguments to the cleanup script. Wrap in quotes to provide
                        multiple arguments.
  --                    Following arguments will be passed to the embedded script${helpheader}

  ENVIRONMENT
      SETUP_NOCHECK
          If set to 1, then checksum validation will be skipped.
EOH
}

MS_Verify_Sig()
{
    GPG_PATH=`exec <&- 2>&-; which gpg || command -v gpg || type gpg`
    MKTEMP_PATH=`exec <&- 2>&-; which mktemp || command -v mktemp || type mktemp`
    test -x "$GPG_PATH" || GPG_PATH=`exec <&- 2>&-; which gpg || command -v gpg || type gpg`
    test -x "$MKTEMP_PATH" || MKTEMP_PATH=`exec <&- 2>&-; which mktemp || command -v mktemp || type mktemp`
    offset=`head -n "$skip" "$1" | wc -c | sed "s/ //g"`
    temp_sig=`mktemp -t XXXXX`
    echo $SIGNATURE | base64 --decode > "$temp_sig"
    gpg_output=`MS_dd "$1" $offset $totalsize | LC_ALL=C "$GPG_PATH" --verify "$temp_sig" - 2>&1`
    gpg_res=$?
    rm -f "$temp_sig"
    if test $gpg_res -eq 0 && test `echo $gpg_output | grep -c Good` -eq 1; then
        if test `echo $gpg_output | grep -c $sig_key` -eq 1; then
            test x"$quiet" = xn && echo "GPG signature is good" >&2
        else
            echo "GPG Signature key does not match" >&2
            exit 2
        fi
    else
        test x"$quiet" = xn && echo "GPG signature failed to verify" >&2
        exit 2
    fi
}

MS_Check()
{
    OLD_PATH="$PATH"
    PATH=${GUESS_MD5_PATH:-"$OLD_PATH:/bin:/usr/bin:/sbin:/usr/local/ssl/bin:/usr/local/bin:/opt/openssl/bin"}
    MD5_ARG=""
    MD5_PATH=`exec <&- 2>&-; which md5sum || command -v md5sum || type md5sum`
    test -x "$MD5_PATH" || MD5_PATH=`exec <&- 2>&-; which md5 || command -v md5 || type md5`
    test -x "$MD5_PATH" || MD5_PATH=`exec <&- 2>&-; which digest || command -v digest || type digest`
    PATH="$OLD_PATH"

    SHA_PATH=`exec <&- 2>&-; which shasum || command -v shasum || type shasum`
    test -x "$SHA_PATH" || SHA_PATH=`exec <&- 2>&-; which sha256sum || command -v sha256sum || type sha256sum`

    if test x"$quiet" = xn; then
        MS_Printf "Verifying archive integrity..."
    fi
    offset=`head -n "$skip" "$1" | wc -c | sed "s/ //g"`
    fsize=`cat "$1" | wc -c | sed "s/ //g"`
    if test $totalsize -ne `expr $fsize - $offset`; then
        echo " Unexpected archive size." >&2
        exit 2
    fi
    verb=$2
    i=1
    for s in $filesizes
    do
        crc=`echo $CRCsum | cut -d" " -f$i`
        if test -x "$SHA_PATH"; then
            if test x"`basename $SHA_PATH`" = xshasum; then
                SHA_ARG="-a 256"
            fi
            sha=`echo $SHA | cut -d" " -f$i`
            if test x"$sha" = x0000000000000000000000000000000000000000000000000000000000000000; then
                test x"$verb" = xy && echo " $1 does not contain an embedded SHA256 checksum." >&2
            else
                shasum=`MS_dd_Progress "$1" $offset $s | eval "$SHA_PATH $SHA_ARG" | cut -b-64`;
                if test x"$shasum" != x"$sha"; then
                    echo "Error in SHA256 checksums: $shasum is different from $sha" >&2
                    exit 2
                elif test x"$quiet" = xn; then
                    MS_Printf " SHA256 checksums are OK."
                fi
                crc="0000000000";
            fi
        fi
        if test -x "$MD5_PATH"; then
            if test x"`basename $MD5_PATH`" = xdigest; then
                MD5_ARG="-a md5"
            fi
            md5=`echo $MD5 | cut -d" " -f$i`
            if test x"$md5" = x00000000000000000000000000000000; then
                test x"$verb" = xy && echo " $1 does not contain an embedded MD5 checksum." >&2
            else
                md5sum=`MS_dd_Progress "$1" $offset $s | eval "$MD5_PATH $MD5_ARG" | cut -b-32`;
                if test x"$md5sum" != x"$md5"; then
                    echo "Error in MD5 checksums: $md5sum is different from $md5" >&2
                    exit 2
                elif test x"$quiet" = xn; then
                    MS_Printf " MD5 checksums are OK."
                fi
                crc="0000000000"; verb=n
            fi
        fi
        if test x"$crc" = x0000000000; then
            test x"$verb" = xy && echo " $1 does not contain a CRC checksum." >&2
        else
            sum1=`MS_dd_Progress "$1" $offset $s | CMD_ENV=xpg4 cksum | awk '{print $1}'`
            if test x"$sum1" != x"$crc"; then
                echo "Error in checksums: $sum1 is different from $crc" >&2
                exit 2
            elif test x"$quiet" = xn; then
                MS_Printf " CRC checksums are OK."
            fi
        fi
        i=`expr $i + 1`
        offset=`expr $offset + $s`
    done
    if test x"$quiet" = xn; then
        echo " All good."
    fi
}

MS_Preextract()
{
    if test -z "$preextract"; then
        return
    elif test x"$verbose" = xy; then
        MS_Printf "About to run pre-extraction script ... Proceed ? [Y/n] "
        read yn
        if test x"$yn" = xn; then
            eval $finish; exit 1
        fi
    fi

    prescript=`mktemp "$tmpdir/XXXXXX"`
    echo "$preextract" | base64 -d > "$prescript"
    chmod a+x "$prescript"

    prescript_basename=$(basename "$prescript")
    (cd "$tmpdir"; eval "\"./$prescript_basename\" $scriptargs \"\$@\""); res=$?

    rm -f "$prescript"
    if test $res -ne 0; then
        echo "Pre-extraction script returned an error code ($res)" >&2
        eval $finish; exit 1
    fi
}

MS_Decompress()
{
    if test x"$decrypt_cmd" != x""; then
        { eval "$decrypt_cmd" || echo " ... Decryption failed." >&2; } | eval "gzip -cd"
    else
        eval "gzip -cd"
    fi
    
    if test $? -ne 0; then
        echo " ... Decompression failed." >&2
    fi
}

UnTAR()
{
    if test x"$quiet" = xn; then
        tar $1vf -  2>&1 || { echo " ... Extraction failed." >&2; kill -15 $$; }
    else
        tar $1f -  2>&1 || { echo Extraction failed. >&2; kill -15 $$; }
    fi
}

MS_exec_cleanup() {
    if test x"$cleanup" = xy && test x"$cleanup_script" != x""; then
        cleanup=n
        cd "$tmpdir"
        eval "\"$cleanup_script\" $scriptargs $cleanupargs"
    fi
}

MS_cleanup()
{
    echo 'Signal caught, cleaning up' >&2
    MS_exec_cleanup
    cd "$TMPROOT"
    rm -rf "$tmpdir"
    eval $finish; exit 15
}

finish=true
xterm_loop=
noprogress=y
nox11=n
copy=none
ownership=n
verbose=n
cleanup=y
cleanupargs=
sig_key=

initargs="$@"

while true
do
    case "$1" in
    -h | --help)
    MS_Help
    exit 0
    ;;
    -q | --quiet)
    quiet=y
    noprogress=y
    shift
    ;;
    --accept)
    accept=y
    shift
    ;;
    --info)
    echo Identification: "$label"
    echo Target directory: "$targetdir"
    echo Uncompressed size: 40 KB
    echo Compression: gzip
    if test x"n" = x"base64"; then
        echo "Encoding: base64"
    elif test x"n" != x""; then
        echo "Encryption: n"
    fi
    echo Date of packaging: Sat Dec 12 07:15:21 CST 2026
    echo Built with Makeself version 2.7.2
    echo Build command was: "./makeself.sh \\
    \"--sha256\" \\
    \"--noprogress\" \\
    \"docker\" \\
    \"docker.sh\" \\
    \"Docker config installer\" \\
    \"./install.sh\""
    if test x"$script" != x; then
        echo Script run after extraction:
        echo "    " $script $scriptargs
    fi
    if test x"" = xcopy; then
        echo "Archive will copy itself to a temporary location"
    fi
    if test x"n" = xy; then
        echo "Root permissions required for extraction"
    fi
    if test x"n" = xy; then
        echo "directory $targetdir is permanent"
    else
        echo "$targetdir will be removed after extraction"
    fi
    exit 0
    ;;
    --dumpconf)
    echo LABEL=\"$label\"
    echo SCRIPT=\"$script\"
    echo SCRIPTARGS=\"$scriptargs\"
    echo CLEANUPSCRIPT=\"$cleanup_script\"
    echo archdirname=\"docker\"
    echo KEEP=n
    echo NOOVERWRITE=n
    echo COMPRESS=gzip
    echo filesizes=\"$filesizes\"
    echo totalsize=\"$totalsize\"
    echo CRCsum=\"$CRCsum\"
    echo MD5sum=\"$MD5sum\"
    echo SHAsum=\"$SHAsum\"
    echo SKIP=\"$skip\"
    exit 0
    ;;
    --lsm)
cat << EOLSM
No LSM.
EOLSM
    exit 0
    ;;
    --list)
    echo Target directory: $targetdir
    offset=`head -n "$skip" "$0" | wc -c | sed "s/ //g"`
    for s in $filesizes
    do
        MS_dd "$0" $offset $s | MS_Decompress | UnTAR t
        offset=`expr $offset + $s`
    done
    exit 0
    ;;
    --tar)
    offset=`head -n "$skip" "$0" | wc -c | sed "s/ //g"`
    arg1="$2"
    shift 2 || { MS_Help; exit 1; }
    for s in $filesizes
    do
        MS_dd "$0" $offset $s | MS_Decompress | tar "$arg1" - "$@"
        offset=`expr $offset + $s`
    done
    exit 0
    ;;
    --check)
    MS_Check "$0" y
    exit 0
    ;;
    --verify-sig)
    sig_key="$2"
    shift 2 || { MS_Help; exit 1; }
    MS_Verify_Sig "$0"
    ;;
    --show-preextract)
    if test -z "$preextract"; then
        echo "Pre-extraction script is not provided." >&2
        exit 1
    fi
    echo "$preextract" | base64 -d
    exit 0
    ;;
    --confirm)
    verbose=y
    shift
    ;;
    --noexec)
    script=""
    cleanup_script=""
    preextract=""
    shift
    ;;
    --noexec-cleanup)
    cleanup_script=""
    shift
    ;;
    --keep)
    keep=y
    shift
    ;;
    --target)
    keep=y
    targetdir="${2:-.}"
    shift 2 || { MS_Help; exit 1; }
    ;;
    --noprogress)
    noprogress=y
    shift
    ;;
    --nox11)
    nox11=y
    shift
    ;;
    --nochown)
    ownership=n
    shift
    ;;
    --chown)
        ownership=y
        shift
        ;;
    --nodiskspace)
    nodiskspace=y
    shift
    ;;
    --xwin)
    if test "n" = n; then
        finish="echo Press Return to close this window...; read junk"
    fi
    xterm_loop=1
    shift
    ;;
    --phase2)
    copy=phase2
    shift
    ;;
    --ssl-pass-src)
    if test x"n" != x"openssl"; then
        echo "Invalid option --ssl-pass-src: $0 was not encrypted with OpenSSL!" >&2
        exit 1
    fi
    decrypt_cmd="$decrypt_cmd -pass $2"
    shift 2 || { MS_Help; exit 1; }
    ;;
    --cleanup-args)
    cleanupargs="$2"
    shift 2 || { MS_Help; exit 1; }
    ;;
    --)
    shift
    break ;;
    -*)
    echo Unrecognized flag : "$1" >&2
    MS_Help
    exit 1
    ;;
    *)
    break ;;
    esac
done

if test x"$quiet" = xy -a x"$verbose" = xy; then
    echo Cannot be verbose and quiet at the same time. >&2
    exit 1
fi

if test x"n" = xy -a `id -u` -ne 0; then
    echo "Administrative privileges required for this archive (use su or sudo)" >&2
    exit 1
fi

if test x"$copy" \!= xphase2; then
    MS_PrintLicense
fi

case "$copy" in
copy)
    tmpdir="$TMPROOT"/makeself.$RANDOM.`date +"%y%m%d%H%M%S"`.$$
    mkdir "$tmpdir" || {
    echo "Could not create temporary directory $tmpdir" >&2
    exit 1
    }
    SCRIPT_COPY="$tmpdir/makeself"
    echo "Copying to a temporary location..." >&2
    cp "$0" "$SCRIPT_COPY"
    chmod +x "$SCRIPT_COPY"
    cd "$TMPROOT"
    export USER_PWD="$tmpdir"
    exec "$SCRIPT_COPY" --phase2 -- $initargs
    ;;
phase2)
    finish="$finish ; rm -rf `dirname $0`"
    ;;
esac

if test x"$nox11" = xn; then
    if test -t 1; then  # Do we have a terminal on stdout?
    :
    else
        if test x"$DISPLAY" != x -a x"$xterm_loop" = x; then  # No, but do we have X?
            if xset q > /dev/null 2>&1; then # Check for valid DISPLAY variable
                GUESS_XTERMS="xterm gnome-terminal rxvt dtterm eterm Eterm xfce4-terminal lxterminal kvt konsole aterm terminology"
                for a in $GUESS_XTERMS; do
                    if type $a >/dev/null 2>&1; then
                        XTERM=$a
                        break
                    fi
                done
                chmod a+x $0 || echo Please add execution rights on $0 >&2
                if test `echo "$0" | cut -c1` = "/"; then # Spawn a terminal!
                    exec $XTERM -e "$0 --xwin $initargs"
                else
                    exec $XTERM -e "./$0 --xwin $initargs"
                fi
            fi
        fi
    fi
fi

if test x"$targetdir" = x.; then
    tmpdir="."
else
    if test x"$keep" = xy; then
    if test x"$nooverwrite" = xy && test -d "$targetdir"; then
            echo "Target directory $targetdir already exists, aborting." >&2
            exit 1
    fi
    if test x"$quiet" = xn; then
        echo "Creating directory $targetdir"
    fi
    tmpdir="$targetdir"
    dashp="-p"
    else
    tmpdir="$TMPROOT/selfgz$$$RANDOM"
    dashp=""
    fi
    mkdir $dashp "$tmpdir" || {
    echo 'Cannot create target directory' $tmpdir >&2
    echo 'You should try option --target dir' >&2
    eval $finish
    exit 1
    }
fi

location="`pwd`"
if test x"$SETUP_NOCHECK" != x1; then
    MS_Check "$0"
fi
offset=`head -n "$skip" "$0" | wc -c | sed "s/ //g"`

MS_Preextract "$@"

if test x"$verbose" = xy; then
    MS_Printf "About to extract 40 KB in $tmpdir ... Proceed ? [Y/n] "
    read yn
    if test x"$yn" = xn; then
        eval $finish; exit 1
    fi
fi

if test x"$quiet" = xn; then
    action="Uncompressing"
    if test x"$ENCRYPT" = x"base64"; then
        action="Decoding and uncompressing"
    elif test x"$ENCRYPT" != x""; then
        action="Decrypting and uncompressing"
    fi
    echo "$action $label..."
fi
res=3
if test x"$keep" = xn; then
    trap MS_cleanup 1 2 3 15
fi

if test x"$nodiskspace" = xn; then
    leftspace=`MS_diskspace "$tmpdir"`
    if test -n "$leftspace"; then
        if test "$leftspace" -lt 40; then
            echo
            echo "Not enough space left in "`dirname $tmpdir`" ($leftspace KB) to decompress $0 (40 KB)" >&2
            echo "Use --nodiskspace option to skip this check and proceed anyway" >&2
            if test x"$keep" = xn; then
                echo "Consider setting TMPDIR to a directory with more free space."
            fi
            eval $finish; exit 1
        fi
    fi
fi

for s in $filesizes
do
    if MS_dd_Progress "$0" $offset $s | MS_Decompress | ( cd "$tmpdir"; umask $ORIG_UMASK ; UnTAR xp ) 1>/dev/null; then
        if test x"$ownership" = xy; then
            (cd "$tmpdir"; chown -R `id -u` .;  chgrp -R `id -g` .)
        fi
    else
        echo >&2
        echo "Unable to decompress $0" >&2
        eval $finish; exit 1
    fi
    offset=`expr $offset + $s`
done
if test x"$quiet" = xn; then
    echo
fi

cd "$tmpdir"
res=0
if test x"$script" != x; then
    if test x"$export_conf" = x"y"; then
        MS_BUNDLE="$0"
        MS_LABEL="$label"
        MS_SCRIPT="$script"
        MS_SCRIPTARGS="$scriptargs"
        MS_ARCHDIRNAME="$archdirname"
        MS_KEEP="$KEEP"
        MS_NOOVERWRITE="$NOOVERWRITE"
        MS_COMPRESS="$COMPRESS"
        MS_CLEANUP="$cleanup"
        export MS_BUNDLE MS_LABEL MS_SCRIPT MS_SCRIPTARGS
        export MS_ARCHDIRNAME MS_KEEP MS_NOOVERWRITE MS_COMPRESS
    fi

    if test x"$verbose" = x"y"; then
        MS_Printf "OK to execute: $script $scriptargs $* ? [Y/n] "
        read yn
        if test x"$yn" = x -o x"$yn" = xy -o x"$yn" = xY; then
            eval "\"$script\" $scriptargs \"\$@\""; res=$?;
        fi
    else
        eval "\"$script\" $scriptargs \"\$@\""; res=$?
    fi
    if test "$res" -ne 0; then
        test x"$verbose" = xy && echo "The program '$script' returned an error code ($res)" >&2
    fi
fi

MS_exec_cleanup

if test x"$keep" = xn; then
    cd "$TMPROOT"
    rm -rf "$tmpdir"
fi
eval $finish; exit $res
‹     ì;ksÛ¶²ùjı
”ñ©¤Ô¤$;Ö©s®c»=qìŒí4ÓI:
EBkŠT	Ò²Zç¿ß} $HÉN:iÏ™9÷jÚ˜"»‹Å¾y½Ğ—³4ñ~UiòàïùôáóôñcúŸıÁ3ø<5ßû·Ÿ<<Ùé?ô·ûƒŒo?}üìè?ø7|
•û°’¥i~\’N²´˜?ø/ûüÑğq¢$Ê]‘g…Üâ7qt-İLª<Ídc$¸aÃ¼wPoÜqKÇåµŒq4JÆ©=Îsï™*½ü`*İ™ÃH`Î=¡1¬¢ßix»?[ÒÙ˜EÜ²jCÜ‰ÛÆ: ¬4ò±õ±õàÿÎÇëMdî†ip%3OMÿöÿdçi¿´ÿşÓ§ğ~°3ü¿ıÿ[>¿ê¢¤§¦-%sáÊÖCqHÊ ’I”H1N3q%ÅˆUûy”&BY4Ï½ÖC˜p9”~!à)Jr™„2¾¾ÒäZ&‘Lr±ğ—"OñÍ8š™¬vm%æ~påOx&ç©ŠÀéDf'!NĞ„ëŒm5É&i³ÁÌˆ:àBÖçY±,“ë(KÎ•'^J–"+’$J&"¯m‰™%Å2-2%ã±û³(ü0.¢|*æ)¬/üXd‘ºb.ãhå$µE/29Vù|*ë’›ùIáÇ€ÌÏÅ4Ïçj·×A(O!¬ 'i‰==¯G+ñã\f	à¸n"”ù4•Ù©—±Kß]q.+"ğâªø¨>¨"L?€l¢kğ‹FAMØÏs9?/C™Ë 'Yh-#•gÑ¨ Ò¸RˆÊ<W[‹3 ›0[‹Ë†?(|¡–
(Ğ¢ Œ‰¦R%íV§|MšÆ™ÎÀC‹Yªòúªç~æÃÊ8#8æA,ÏQ’ÀhP©¼?´‰i¤Ôî<²A|g3h Ãı’¼Å 22–¾’¢3Z±±_ÄyW¤c£'Ç[U%AèW/‹(oJˆ\©mr€³P+P‘x;•‰(TCC	È”û:báƒ|ƒ)™ÁÍÀÔ`Ï5š(y3‡}›œù¿ÂzÍóIæ‡RBX,¦·Œd?›àê,"ôù•eQbDöDˆ`âtI<§¬:–òæ›M£=¤Ñ$‘dëš
ˆ@ÈP5Ä¢EeoC2LWûÂ›]GbÏŞª+	
½ÇHê‰¡0n~):-´--XF*@“hŠÖvxË$ì*¬öÃ¿ö£˜´Ç²ú	(b1"ƒgÛ×\c÷„ébÏ¸÷—~ØYT¾uUÍÍzîWmöÑS¡µÛRe÷3ğÀÉ/’8õ	ªÔ_ğ&xw¬.N*¡ÈÜò„Â-Y¬’š¾í!‡Ñxiá…H‚fêXQğó;ìxhcÖlöî.ä¶K—FÒ…\ÎA÷AéodPäh3š„š®R¨ĞØãZh!D¢WŞB¯ÌÊŒ®™l[f`P³•øáUtrq‚ Ç.7tcâvãVş=ZäºÆ|ÿÓÑùÅñÙéR[I¼W£Ì„Ğ}¡À¶¢qTÆ…îXŞø³y,w?½Tıö××üS?Id,¾gU¾Eµ~¡Épe`V¹g wà:î¸zª§Ãí8Å˜…{§ù6ĞµàQš¡Çß;‰Å4
p‘A\ £…ŠÆÕÁF‰Ï§ş8©şÍ‚îçIÇ,iÑ„ıjUñr”NÚjiy'œaYâ–æ®@fpc4ì£&ë`èé]˜EY›ùı~-‹ävÿwÈ FùqZ„ÍıĞĞwm‡Ğãª˜ÏÓıíhi‡DÜŒıÒÉ20¸]ÈD¦ïˆY™õ|°ü¯È.y4@æ4ø]™ïùàImòŸV_½®5-BÈÉ‹¹‹9qCZÕ€%±*û:l$Öõ´Z'@€P3dÙ*öSzÿÁ†‹vâ-æe?¡ë‡ìÒKÔK@ya¹q•P“µôíóDÒXõ~I (l .dvAT½€’µùe™‚mÙÚ |3p/1¢e9k­^&7½(xÉU†G™À«4%œ72ujéP¡ƒVüã1‰i^V DLcåÀ6?×MR™f`ŞÓÏ“–=‘&œB}²Ë2ÒÙQI83µ€?‡”òÌ’êe çé&G×uRó ü"*¦çğ‡ıss#ÒG˜o‡oØ†b©lIçT<EšÀş°€!Î°Û` ñk:'zqp~üúrxpöêÕñåğâ_û{ÎxçÛ”O¿ílË'ƒ'£Ñã0èï<íì|·ıô©?Æ£àñÓ¾ƒÀjh.œk‡v<ºAıÀV&!:î9›èÇ‡×iÆÒ5×}İ.íù#†é/äl~Øs¼şkÿôôèdøÓşÉ›£=‡~'Üß…³©ñËsPÒÚĞoö6×âh£V‰ığìíéÉÙşáğÍùÉSU¨œÅYÁ¦hO²ÈÖpm®£P#}~ôúløÃñ	,ªô©ú›T	dÑ±&n® sZ–!‡ }¹1ô…¼)øoá«×eşŠ¹jÇ|sqXZÒè¶6¬
›²ˆ€½Gş¨+Ö-ÑÕ¤x©ÏŸ·6¤ò’G‡½v»uxşóğüÍéŞæúi×ıØ"lg§'?Ãëòy×íl÷ß\]\îŸ_Â ı•Æ!˜Cœ|'6!ÌLrÑGY†i¹†f¼L `y¥9›Û~WÓhœãò¼Q¦¼køXã¼Ö»“Î–Ô²¢m²Ÿ5ğUÈ )•\ë m—Iğ5iÙ?¢aLSáÇà$ı2c@Ú.¦"6;êé?Å@ìÂßn·¦‰lµ´pyí,aNNÊz»»/WAúH¾‘;|
ÙšÄÅ`rœ®~¢…¿øz[ğÚ‹ä*Í7YX[¯¡½KL3m^L›ª™vƒ«¶‡D ÏÅ€iÔŒLJ—…B±ÒöOğ£§Cú©Î‘.eÊfïà€+¥!µ
T§+ş 3àwÂ½ŞşÇíì…òº—à¤·_|=h}D/®µt8ÉÑ›ËàJ¡÷ÇdŠ]ß@Ü‰@c´&SC ˜Øs^0dƒÙ…œı\w^ù¿z¯¢$ÍŞy¯ı<˜şÒ%‘ø1ÿü³÷êU×Ğğ±ï™Ô}ÑQE ñZu1»×Hj™	vz;{\—tq"0€™ëo— K¾®U÷ÕZ‰Cn :cH¹b^DJr `İ0öËZMhøJˆ^¯Áx¤ïú÷ƒ¾óú;ŸÀòÔ!ÃrËå-¯"ŒfØŠ/¼dÑom€[Ş0“ñØ‰jŒjúÎºv ı²¬EZ)¤ÉÊ;½;–
€¥’ L»XŞ©'Ö+ª‚İ§f9î8c´öÜ€¼¤]^³»‚ÔQ”E)šˆU¥ÂKujÏÅ:µK¶Örÿ
Ê‡(Á€i¡;4uEi
µôã`CkXñĞÈšó¹Ğù'¡k½¢sô®Î¬ñ››Vkc¹úä:ìá0ßŠ ê)|g[¸ãA×! ‘´½ˆTÙÙD„p!Ï¡ç‘­ĞZŸ¬Ïõ	“{&h˜ÍîçuÙ  {yE Ìµ@wgèCL·~—YJ…êÉÒv,QXëK²àß‡ı|3¢7åbs#‚áwÈ¡U­²ÛjEj	Íš¦ƒĞ¹Íz<2ChÈë#a[¨XGy"ñgPûe]{fQ ‹OÇù#Ñ¥wñü¹x(Ş^œˆm~u÷0ĞÅ—cˆ—	S}°İd-ae3Œ…Ş®y·D(ÁTÁÔ¡ZdZtP”îmÌãP«ÿŞ&,u¢µ¥g’…ó¾¿³óî»ÁóÁìğèõùÑÁş%Æ¬·ûç§Ç§?Ò`ö>qª	xROŠ5‡Rš0˜ıC‰(=¹>/
`¹ºéØ£±$÷E'‡"N“‰¼§»ÄAn¼êÉ¬ÈáõàdìÔ@(t£JEåKÅ!5_ …•§H!uŒˆ”½î«C&£›XÖÁfƒ˜ufBÕË ö„"gæG|¤TÑ¥0ëÓØ@÷oP-½ƒ<‹¿9Ğâ-ı(¥V†uV
Ü/|¬ŞiN)7¥rØ#YT±”s1è£òLd>´×Íª«½İs¨v;ö—¦#
J}ÈéÆã(ˆ¸½Ã»&¦¾=™½T•I[mÖ°L·¢¶ÙñVà¾şZ§œ›Ç‡z5tÅ9™7:,<dšÍó¥Áb%dNÜ}€}öã,šLs¡¢$ ^Î&;9åt 
[ŸÒÙgCvã&p)½ø(F0H_ûq!õö;›†oJ7¨–rB?äîË’»†,¼ 1¨£:¸kº›åHõù\—$WO+,¥ì*)noE•Ÿ¿á³İ'«ÚJºı¦ÛJ˜•&XuLtáßoªé0°øçvõ½ÂôÁt{kûE™¥ÃÔn•½Õ‘ërîô‡³İF?‘‡d|$Q07\ÖìÖ×¢Ò
JfÖ«Ù¬šŠåš5>T#[vvoĞœ“[ûTÛg®]ßW¢â©ZrµÜ<×èôv-ºò`|•§±.´ÀOôé©Y£û%ì1,R|—Uc¶lOık	8)k$‚ºÉ9×öwéhâÿş5và+ˆH	°•|¨8R—‰PCçõî 7"EïÚÏz0»gTşX¾„T¹©¼mC{á6ê&*ÆUw<ä[3èIf3ˆ°^†¹ã»×å/¨ù8çpå|ÿ½{töƒ³UN€+9Ïy$TÏ‹Üxa–üŞ_ü)|UpPıåP6ì”rÒûN·NÌÖÓu!Ø/·lHs¤»
<!ÚPN=íbˆœQ]!a½¸çäHgx ¯ošd„n×L+gcå-
]3‘;JyšÆ^Õw_™ùS¤¢»oñLÒA×CŸ 2Bˆ¡`c5½
1¹kƒ´ˆÖ] ´È„%/mº[tYABâB¡"A“:8:± kÚªî*İ³¦êò”Sg²ôû4lnNd0ö~ÿõ± +*ŸSX…FŞØ7TÛ"tŠƒÜk~bŸ¦*÷ [÷¬Úå9xğÙ¢½Š–X ;âdµ$„ª5ŠÕî}¢`´®FÛ”ÅßeQÔR8À&÷˜øpÎG®¯@ Vœ¶¨5äò|è`x..“Ş˜Fy;™ ê€FŠÎ§„öQbÈ0µÎQZXK3¯q,Å·ø`Ú§˜Bšl»Å>ó©³1Ãœë·Xí½Õ€|>Ä{6{›ÿÔˆ\ÙZ%nVŠY"ÎiÄZ÷LúxAL¶3É²¶l·ïtêµBß{Âé×ºFÅkÌ®^ƒÖ†¯óó
å^Qaßß~N¤Î—AÚe’×.sø6eğ¦ôh{8	ç2½%·‹9 —ş¬¼­†, H™ínvVEâ˜Dûİ.ìxË_Úø§~¾¯Ù»{$ÚQØ.zÑŞÅŠ^lól|ñn—âL¢ºÍô—ÓFycûÙÜ±¥˜îÚ7+rTjW¬ÄÑ.DB9ŠüÄ€‹_8¿°rzñ(S1*’¼pîÎ|5G45•³U”A2U³ Â8»xu€ÁE‰sˆGJÉì×f8ó-È!­²®_ä5dkØ—Súª‹L/1Ä5J/,>Úª÷¾ç=êõÚkÅ„uyÔ¥<Òt5l„úø
>ƒÛÁã[´ãe—ß4(C
uIÆÄÇ>8k{=ğ(M¯i6k‚î Ï¢är{ÿ.pğÁYø»õ°¨–y0m »øWğrÍ5ò¡•ŞIc;'êl‡sfjP„Óµ7>µ¯c– >Åß›+'êº)·6±.UÍóx0½6&Éo}*±wùºOpJGîƒğ3îÆ`£¡Wœ D¦\õÈöõ­HÕEı^©ëWH ¬ÿé‚F–P…™P‘B„‹éR
õ<ö—åİ…oaYÃSşMÑ®H°„¢mÌ°ÚÚ?‹ãªú¡ ¦£G½ZZ½!LÄı2DtúéOü(±®Ç2’-"ƒ«&	^‰çÄ 1€™Ilc,|òsÃ±&„Wr¬Q–úº6İk˜ğ=a*åˆ/4Ïg|Än®)ÑZYcs÷OpRu»•â»ÁÕ]–„Jº»K¿üÜ°º³S…™rGwîDm÷EW—a˜£/ŠBˆH‰İO0õµ¬±ªÛkãí› ]ö›q.ùå6&«mËÛ®i¤aZ9cïø@l3hÁã®›¸:­g½Îğ°vWgZ¡ğØO†|ïÉE±VK¬64Qe®§R4{+Y¡ÊÇ8Â¼‘­äŞÁf <9Vç‚võJ+ÕM6±bcu«Ğ]5:­ÕA_ä”³¹!«Ò¸.÷0¢|Á$sæŸ0ªY¹hvQìN`³ÉvojÒuJÎ*®U¹e­ˆmúÃ£Ë£ƒË£Ã]¡UOW©¶éC©®òtN™ú[qºP^Ué¾æ,¸_·¯O-»jÑ÷ï•9ñyNÏ*hWÔæï±0«+±Bœ†œétuô•ÅjşPË(]“ šüO¤LòQåÔ“h™,P®é¯’öVÁ«¶ñáñÅåùñKˆ‡‡G§û¯‹Åğ/g9·&İZM—¿$;º/9ìètáîŒH'e>t_:d`ëak¹íß[%Bò»µ€µ,HC~»ÒNP'@¼¸TİfS}Õé35díÂ
²öXAßêã…šf<ú-Â<}‰Aü½Ëåë8ŸİæØ°û4‘ë;ëDÒ$cŠ»;4¯ºŠOé€òy™9!<:;ÙBd˜ù óS¹>²£óh¼OJ—~;’®ÇPŸääò¢ÄÚõV¼œ·ÎüXã¼ooõÃ3R>ï›ÿÊ¡jÍi6¶©¼°ÆÁcó¹Õß´˜¯l_BÅ8*C§ün(•/¾œoœ~|«¿Œ "
Ì·™DÕäh*_şÓÌŠØÏâöRK¢1¤AåĞU”Hk,šÍ#55ß¦Q¦Š\š¯È§®—æ›LÁïëgà&HÍ— *ö(ø’eŒeKğUŞ¬iÛx+âñ nÈš»ò> BIİsş1•1<¼Ò‘á-x¹>0Ò¿]5pg¿©='ğİ@f9şpˆNÙñgdÄ?Ï‡Xcì9Xu¼ó³`
¹^8¿š€¤ƒnßE˜™ì
şá¡;Zî‘Ç‚ù½+¹¤»Tæ„ÇWÁ/¢v©·£ê•¬‹šXDy—9ê˜ÌúS:û°È4Fô¡ğâbšçşö›)Øªr¤mA:‡G/÷O‡?œŸ^î%`	¦Ğo—JDKÂeêöM#O­c3` İ™è?{ò[j+Bªñaıšï½s¯Äz“ùä½ƒ?î»OìNùt–BIûMöùS(â 'F+ŞÓ=N3[Ñ/4•£ƒ˜ÔÿÔ6psQ›Xyó˜únƒzÓª¾6Ré«I7*'wÜB¼£:*¯(?åQŒ¹ø9ô¹/ÿB¾ºáå¹¹Ç´ÚàÃˆ‰ŸD	^X‹ÿ·½ãım£J~ÆÅj±q’v·Msnj?AO 8qjÄ‡“"YN¼®­Ø±ñÆMQZ'îÓÔœr-¨:i‰¥Uÿ—*vòáfŞï÷ö­×iÓ©o(­ıö½yïÍ¼3³3cĞ£äÕùæ9ojöLráqqQ®w4«ôÕÁ…~m‘Úm¨£©÷93	€8æXN»DBôj«š¦(_‚B´Eoù,Å€„{¡¬”Ÿ Ì ›
·y•IM‘L$‰B`œ°ş`“
×gnU.•1 æf\«{š¤kkË^y}¡8ÁÿWÎÎJ£3(hsóå,1ˆ-Ã¢>ŸRuC˜'Ux§"´çl,sb”-­Íh)Ó)ã2¬À\û“Ï?ÿÎùW•ş[İ”@ü¹ ¬K““†D'¾+×ğå—z9<ûrxò_×aX,µ[GÉÆIˆò[»UÕårœÏßh¦²G¹èßô*‰1R\WÚ”"1	Y_ôºíºtE@§³:šî“f«GŒ@J–É¥#@#àîN ÑÙQ\7ÈƒTp†­®:Ó<o¬®hî„ ×\h©ëA¼Ä/­‚‘Eàt·sa~¯‹$ët<º—ÃS¹èğı;Ûae†G–p<† Êjx}õd\lï3¹‚í9í>$"+ÓÁ©äj¨âÒiµ3M®Ödî•“—Œë•`FL§{ñÔ™°rÜëñ7İ+$Æù7Î½ÍRá‚GÎZ‚’ß¡_Ğ/:<«h°®‚°åH9E5í‘dAËk“•FEmÃ8Å”­4~¶Û[{«kqm¹
’}ı}wÛ¡	[w	l¥>=$V˜©> `}ù%ü èÂB_ëƒİÕ.Æ$Áò'Ò÷à1Ú%IdV‰ÊE‚e¿ \VJ.2ØhÜXcÆG'"Ÿ<
fBæÓ\ğıGBÁ%0Í
Lü@W˜€ÖnrOq©ÊÊÂ§ÁÁ~/5"ï¾?èv$BĞSAKLÖ \Àò !é:‡ÅéNLWÖJ¨Ÿ¦Æiíí¹›§Ë‡â-—˜Y "c!ç”ƒÕV;yz¬Á.Ÿ8k¬0¶äpÅÚ”¹Ë†!Hlƒ!´ÆQëccw/¶`ÓˆpøfiµÑ®á¥Ï·öbÌL±z40«ñ(RFÛg«+Ú¼Mèn®œP2h4Z—"¿±”¶$©XµÊqÛ">O¬,. „°£ìúb8S”]e(E…Úğiv×êƒ^› òµIt+TÕbŒòŠ§®”Ÿ3å1MÎ#WÓZñOâq"5¢åğœƒ/<6ÓÇêŸùŒOk’™Ü—+sv35Ë½×à9z¶‘Ôe½îR“ibn
’áªæ•ƒ²eÍb+i,Ïè2_GMi]ùœ;ZõT…-G“]Ì–6Ö8·ì˜¬×&V‚Ÿ:ğÑdµıWL]†ºîú¬Ö¬$ˆÈÓ<çß>7?±æ)>ÒÕŒñVZ^¸–+ŸDnš7~!}N¿»"¯øn/F,µå•;µ¥wæõãH½OüÔØäi¯.¼BæĞ57Å9××Zkô¤ïşYq­_ë×H$Í Ç<¿+,aeWÄ¯AânSb^Eñª#^‡hõ¦*€¯YkS¿s”µ½ú€ÄÒW$ …4}ÅÑ²ğLó?³A<©äÏ,ÿó™J%+ÿûügæ¯À?.ÿóÓÉÿ<Hú$t¼rf'‚.„^x¢İZÄ„’nƒ#‘Ó>Üª1ÍDÎŒ¥‰û}Ï?¸ugo÷[­sğàÚÁÍ«£ëÿ;øxş¦ÙÕÙCu‹½ÿ­Òã¦ºú~/&ï€I`{ı×aç]®µA1‰§1ÂQÈxH§{w?mŞ]ıhûãıŸw÷w¿Úÿqwøå¿@´U‘ÿvïêğÎO{wığ5|]ÿïğ£í½İİ½û[{vF›¿ú-%ÿ*2Å·Úìf ŞÑøƒ‚,ÍM2ôØCŠmÜ$S•ó"x›–š]hÆÃ²ÌujF.FAíq­·Lrø1wn.9€ĞÃd
­v)àIu•64–­W€’ŒêûÉŞ¥øêz0)©)è×Y®·ú^Ğcor’ô&l¨åê/YhK¡ºX[üŒÚ!<‹Sd8ÇJ)uJõÒ¥?•æ§åšXêaœJVwÀbÀ!kÓ?ûÊSkÁú~ó½İûÃOn{JØ¼‹†Ö £»Âc¯-±|ğ0ãàá×¬(ÌXÈq]¾lyHóæ®&ÁW{,e…$æŸ…¤)“Tn›™ë5èÔúË^t£Ì”uI=‹"6ª¢EJ8MsÚº¨@Ì3šµ¡›T#åÙ^‡Œ=u‹-íøÒ6fšöÏÓO`<×À¯ø'ÙGüW9]1ÿcöôN;ùïÉÕÕVOòN/bw¢¯]Šş4ÔÁ3¹JyÅı¨¸®}'	&A¹©ƒz[%?„5Ôï¤FÛˆC>F«;ù$ÿŠ4•-â®XÔ°°œ•üÄãŠôù‰ùæ2Õòy³Óôœ¤…(a`â÷ù–ú¬§¦ôÄîMËc˜eÖ)ÓŒ:gçNwJI©>-³-¬”=>\¥UÍ;øÒ)zŒ·yÌ†÷XVñK‹Uö¯p^5”yÑ»pNÔ0 •>E:­Cö_"¦[íy‰É0PÄ(LrV:ÌÆ`P”Ñ'#Å¹~UÔâ'Ï™—ò/H“J1o¾®É.^±Ô§-œô‰¯ÈDHiÆíËšW…Ò„J0f®k‰j´À¬6£Ô`¹8Õ*Dê¢É¯¢º©¦@TUv#/ò+FWü"HMv&â*LÆÌ*/ı…L¦–àç‡Ÿbù³õ…µĞ“ŸdSóKv³ÌR‚ÂìZƒ^!Â˜)nm>Üº¦ü¹a–›ıo¨õ/yM3ÊåPS˜6ò«˜ãÏ›°›V¼©Á˜¬ÁïŒe²‘‡v3½v6,SÉ3×Éd<¾‘.Ï_ËâÏäs.ÿ7nmgcÛ˜°š¹üÆMœT˜Ë¢S•ø–ªc˜¡–iø2&j«d”(cÈœ,4‘KŸÓ7Efêgµšø8a™nL•Œ!Ú¦g?U8¸ugÿæÎÁÎ7£¿~/¬&ûÿ¹;üÛÏ£­Û£OwFŸCÉ/Ç=a_ŞşûŞ½íáõï½âº¸ ®$ŞğÚg£~wpój†½}@ºÄ)h	ÒÌ§£~øïƒ›£/~yUïú¤"Ä[}Å8D Ê{_Üg ²¨ıêÂê§”;pàÀ8pàÀ8pàÀ8pàÀ8pàÀ8ø?îc„°    