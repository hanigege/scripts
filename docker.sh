#!/bin/sh
# This script was generated using Makeself 2.7.2
# The license covering this archive and its contents, if any, is wholly independent of the Makeself license (GPL)

ORIG_UMASK=`umask`
if test "n" = n; then
    umask 077
fi

CRCsum="857899676"
MD5="bbe4973bfd19cb85b021e02e8afb7f8c"
SHA="52a97aeb3af060c1738342cc231a8169d87bd12570a032843a3a44c5433efa1b"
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
filesizes="8514"
totalsize="8514"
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
    echo Date of packaging: Sat Dec 12 07:05:31 CST 2026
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
”ñ©¤Ô¤$;Ö©s®c»çxÆ±3¶ÓL'é¨	I¬)R%H;jÿ~÷ $;é¤=wæÌÕ´1E,v‹}
z‘T³,~ÕYúàïùôáóôñcúŸıÁ3ø<µßûŸ>}0x²Ó6 8xî¶Ÿ>Û~ úşŸR2Vò,+îƒK³I•óÿeŸ?Z>^œÆ…·+Š¼T[ü&’…ôQ(ğÚëá·^”…W*÷@_+?WºÈrÕœšd?Êa8Ç¹¨Xş8N”ç'êZ%8§ãÌÈæ…†÷Ì½e8UşL~`$0ç‰™°4¬ãßix»?[³Ù˜EÜ²êBÜ‰ÛÅ: ¬4ò±õ±õß³ÿAo¢
Ÿw6ĞÓÿû²ó´ÿdÉşwƒgÿoÿÿ‰ÏÃ¯z£8íéiK«BøªõP’2ˆ£t§JŒ³\œÄiùAÄ)ˆ*Idg©ĞaÏ‹ õ&\Ncm^xŠÓB¥‘Š„ÔBŠ0K¯U«´7r!ŠßŒãI™+Áj×Öb.Ã+9Aâ¹šg:Ÿ+˜F8Án2¶µL6Í
˜v>#ê€YŸçYT†Ä²J¯ã<Ka¸Ğx©`X‰¼LÓ8ˆ¢F¶%fòJ‰EVæZ%c1–³8‰eoâb*æ¬¯ˆe"òX_1—I<‹’ŒŞ¢¹«À|1UMÉÍdZÊÉBL‹b®w{èYu`ŒVĞS´Ä™×£•È¤Py
8®—ªbšEÚî…2ËØ¥ï¾8W¿•1¸>ñªø/Pı¢Ë(ûd_ƒÛ›À0
’hÂ~Q¨¸a|©B…ÉÂhAë"G%‘Æ•‚›×ö¹ŞZœØ„İZ\6üAá½Ğ@`Lô0S:m°Ê$»Á×¤)`œÙ°˜eºh®z.s	+âŒà˜5°<GHC«A•RğşĞ&f%ÒW¸óÈñÏ`	î„8'àÍ(•Q‰’Z‰ÎhÄÆ²LŠ®ÈÆV=N·–T•a^½,ã$úPA@\Ê4h3°PH Î#£@eâíT¥¢ÔKJø@> Ü×1äNÉ,n¦{¬ÔD™ªsØG°É™üÖk÷¬œOr)Ma	°XX˜Ù20’ıld€«·°ˆPò+Ç¢Äˆì‰Á$Ù‚xÎXu+äÍ·›F{HãIªÈÖP@Õ‹•»ıK’aºÆØì&wöVSIPXè=FÊLŒ¬€qó+Ñ¡mÁ2RšDSì°±ÃXv¨`Wa-°òZÆ	icõPÄrDÏ¶oşøÖî	ÓÍqï/ı°³¨}ëªšÛõÜ¯Úì£§*Fkw¥Êîg€“¿I“LT¥¿$àM0ğ<şX_œÔBQ…ã	…_±X')4};@ãñÂÁ‘ÍÔ±¦ ‹;ìhcÎlöî>¤®ŸF²…BÍA÷Aé?¨°,Ğf	=]¥P£!°Ç+´Ğ)BˆD¯¼…^™•]3Ù¶ÊÁ f+ñ#¨é"ä:â\nä'Ä!«Æ­ü{´È÷­;ùşÇ£ó‹ã³Ó¤¶Šx¯G™	7 K¡Á¶âqÖÆ…îX}³y¢v?½TıöNĞ7ü„S™¦*ß³*ß¢Z¿0Æd¹²0«\sĞ;pw\350ávœaÌÂ½3|[èFğ¨Ì‰Ğã€‡ï=‹ƒÄÍ4q‘aR¢£…‚Å7ÁF‹LæS¹Nª€ó°ûyÒ±ËDZ4a¿^U²Ø¥S®Z:Ş	g8–¸e¸+‘œÁ-û¨É&ffqÃf~¿ŸÄ‹2½İÿò‚ˆQò ÉÊhy?ô]Û!Ì¸.çó,G;Z¸!7c¿r²n2é{¢cWfFIÿõCÕ%È¼%~Wæ‚0mLşÓêkÖµDÍˆròrîcN¼$­zÀ‘X}.%ÖÍ´Ú$@€Ğ0äÙ:öSzÿÁ†Ëvâ-æe72¥+#véê „¼°Ú8‹Jh…ÉZúöy"YZõ~	I (l(.T~CT½€’µùe•‚m¹Ú ¤¸Ñò‚µÖ,“›^¼TŠ*Ã£ÌàÕ†’K™‡ˆÇ&‡‰Œt¨ĞÁ
+şñ˜Ä4¯* ¢ÎFf°r	àšŸï§™L30ïéçIËHN¡>Ùe™ì¨"œÛZ@Î!%ƒü³¤fÀyºÍÑÍD“ÔüÅÁ£(ÿÓsøC†ş¹¹é#ÌwÃ7lC9ÇT¶¤s*D"KaÿGX@DgØm0ø5½88?~}9<8{õêørxñïı=o¼óí@©§ßv¶Õ“Á“Ñèqöwvv¾Û~úTÇƒñ(|ü´ïá°šïÚ£? ~`§	“÷¼Í?ÌãÃë4ãFåš›¾n—öü‘IÃÌr¶‡G?ì¿9^ÿ½zzt2üqÿäÍÑÇ€^¿şïÂÛ4 øù9
(mm˜7{›kq´Æq«Â~xööôälÿpøæüdÏ«+TÎâœˆàRt'9d¸6×Qh>?z}6üáøUùÔ ı€Kªrè87Wy­Ç‰C0>ƒÜ
z‚†BŞü·Døúu•¿b®Ú±ß|V4º­«ÂeYÄÀŞÆ#Ôë–èR¼ÔçÏ[JË$ÃÑa¯İnÿ4<sº·ù‡yÚõ?¶ÛÙéÉOğºzŞõû[§gÃı7—g—ûç—0è~¥qæ'ß‰M3“BôQ–QV­a`¯XŞF¥EŞæ¶‡ßõ4ø€<oT)/ÁZ~Î8¯††ÍÂîÂd²%u¬h›ìg|2hJ-—Á:h×e|CZ.ÇhX…ÓLxÇ	8IYeŒ #HÛÅTÄf§ƒB}"ı§ˆ]øÛí¶¢,U­–.¯%ÌÉ	RYow÷å*HÉ/åŸB¶&q±˜<¯khá/¾Ş¼ö2½JAómÖ6khïR3ÅL›Ó¦j¦½ÄU;@"PbÀ4HjV&•ËB¡8iû'ø1Ó€!óÔäÈ”²Àe³wpÀ•ÒZºÓ€ğ;á_oÿãÁvö"uİKKpÒÛ/¾´>¢7Z:œèÍUx¥ÑûcH²E‰©o îÄ 1F“©!PLì9/˜@2ÁìBÍ~®;¯ä¯Á«8ÍòwÁkY„ÓŸ»$Ò™ĞğO?¯^u-àûE™CmÑ]†¯u³»qƒ¤‘I™b§·³ÇuI§ê0sıò`IšZÕr_¯•±ä¢3†”p æ›X+ÎLlz Ö~¹@k_	Ñë-1Ş éƒşı ƒï‚şÎ'°<DÈ²ÜrFyËëcvâËÆ/Yô[à–7ìd<U¢£ƒ¾³©Èü…,ë&«Ò‡tåÙGÀRI	P¦]¬ïÔ‹&ë•UÁ‚îS³wœ1:{nA^Ò.¯Ù]Aê(ª¢MÄ©RaÇ§:µçcÚ¥[k…¼‚ò!N1à†aVšMSQ–†Úúñ	p¡¬øhdÍù\hƒü“ĞŒµ†^Ñ9z×gÖøÍ‡Vkc±Jröp‚oEõ”¾³-üñ ëĞÈÚ^Dªìm"BOøçĞóÈUh£ÏÖçæ„É=ŒÌf÷óºl Ğ½¼"æZ »3ô†¦[¿«<£Bõdi;–(¬õÙ?ğïÃşÇš¾Ñ›j1„¹Áğ‹;äĞªWÙmµb=„„f	Í²ƒ0¹Íz<*CX’×GÂv£]8æuÊTÎ öË»öÍâŸ‹G¢KêâùsñP¼½8Û0üêîa ‹/ÇˆW	S$Ønº–°¶„ÆAï×¼[G"RàBª‡`êP-2-:(Êö6öqhÔoƒ:ÑÚ€Ò3-ÆÂ{ßßÙy÷İàù`vxôúüè`ÿcÖÛıóÓãÓÑ`ö>õê	xOŠ5‡Rš0˜ıC‹h3¹>ï`¹ùÙØOâ±"÷E'‡"ÉÒ‰º§»ÄAn¼úÉ®Èãõà•dìÔ@ht£Z…eÅ!5_ …U§HuŒˆ”»î«C&cšXÎÁæ1çÌ„ª –Cí	EÎLÆ|¤TŸÑe0ë·´€î5^FzE|s`Ä"º!ô£ŒZÎY)p#±z§e,uJ¹)UÀ©š N”š‹A•g¢Š¡»nVDèíGµÛ°¿°	TPêCN7ÇaÌíŞ51•ZôTö2]E$cµùò€cº5µÍN°÷õ×&åÜ<>ôĞ«¡û{(ÎÉ¼Ñaá!Ól^,L+!sâîì³Lòx2-„Óz=8›ìäTĞ(l}FgŸaÙY‚›À¤ì:æ£0Á }-“R™í÷6-ß”nP-3ä„~Èİ-–%wYxa‘`&PFup×L7Ë‘:šó¹.I®™×X*ÙÕ>RÜŞŠ:?Ãg¦OV·•LûÍ´•0*L°š˜è2Â|¿©§ÃĞáŸÛuÔ÷º¶fÚ[Û/ª,¦vëì­‰Ü”s§?œí.õyDÆGsÃUaİÀn}-*ã¨ ô`æ`½†Íº©X­ÙàC528±eçöí9¹³OÕé°{æÚeñ}%jê%×{ÁıÀssÑNo×¢«ÆWYñš›BejNOÈ–º¯qÊÃ!µ„ï²nÌVMã©¼V€“²Fò(¨›œsa‘!şo1¡!à_kRCDJñ€­ŠàkDÅ‘ºJ„–tŞì¸p#Jô®eŞƒÙ=«zğÇñ%¤ÊËÊÛ68Œn£n¢ò`\5yÇC¾5ƒ.d6ƒXëiØk0r¤Ùµø>Á°@ÍÇ9‡+ïûïı£³¼­j \©yÁ ğ¤z^Ö³ä÷şâOåäë‚ƒê/²a¯’“Ùwºub·®Á~ùUCš# İĞà	Ñ†
êi—sDäUˆš
	ëÅ='G:ÃxsÓ$'t»vZ5Ã(oQäÛ‰ÜQ*²,	ê¾ûÊÌcß}‹g’õ,ºú(Bk0ÔˆÉ-8dD´æè¥E– yÓİ¢ƒÈ
R
•®rZ¬&± kÚªï*İ³¦êó”×d²òû4loNä0ö~ÿõ± +*ŸK¦±
!¼±o¨·E˜¹7ü".Ä>Ít@vîYµ—DTàMÀkäc0ˆö*bXb‰îˆ“Ô’ªÖ8Ñ»÷‰‚Ñúí²,ş.‹¢–Â6™¸ÇÄ‡s¹¾:ypÖ¢^ÔGÈó¡ƒá¹¸HLlzc]äíTŠª]j:ŸÆÆ©%Ãô:Gé`­Ì¼Á±¿øå/¶}Š)¤Í¶[ì3¿Q&³ÌùRøåjï­„ä‹!Ş³ÙÛü§Aä«Ö*q»RÌqÎR<¡uÏ”Äbª+”es¸}gR¯úØ^¿Ñ5z(^cv-ğ–³1|“Ÿ×(7ğŠ
ûnüöSV"u¾Ò®’¼v•Ã·)ƒ·¥G;ÀI8—éıKqK±œz%gÕm5dAªlw³³*j¯ÀÀ$ÚïvawÀ[şÜÆç$»áç[ğ*½ûG¢Gíª í]¬èÅ6ÏÆïv)Á$ê¡»L9m”7Ö°ŸÍÁ»Q‰é®íx³"Gı§vÅIİB$R£X¦\üÌù…“Ó‹¯@™ÊQ™¥w×p.õÑ4TÎUQÈLÏÂ&ãìâÕ-Î"©4$w_ÛeàÌ·d ‡´ÊN¸~Q×­a_Lé«%\¼`z‰!nY! ôÂâ£­{ï{Á£^¯½VLX0P@@]Ê#mWÃEh¯à3Ø¹<¾E;^tùÍeH¡>ÄŠ1ñ±ÎÚ^<Ê²«›,Ÿ-ƒî Ï¢Õb{ÿ.pğÁùğwëaQ-‹pºüízà_ÁË-¯‘­Ìv˜LÛ9ÙĞd;œ3sTƒ"œ®½ñ¨{³jğ)ş®Ø\9Q7M¹µ‰u¥’hv˜ÇƒéµÁp0IŞx+©ÄŞåëRæç'•#—à#dÎ½Âl42ñŠ„Ø–«Ù¾¹•a©ºhŞ+UQó
	”5ğ?]ĞÈ³ª0{*Öˆğfº0D=Oä¢º£{#mc ªjxÊ¿)Ú•)ö‚°1"!Ú&Ü «m\ñs8®«
b&z4«¥ÕÂD\Vq$¦ÓO9‘qê\e$[DWOR¼ÏˆAc 3'’ØÆ¸‘4$Ë±!„W
¬Qæº6İk˜ğ=a*Õˆ/4Ïg|Än¯)ÑZY{÷OpR}»µæ»Áõ]–„Jº»K?ìÜ°º³S…™rÇtîDm÷E×”a˜£/Š#ˆH©ÛO°õµ¬±ªÛkãí›°]õ›q.ùå6&«mÇÛ®i¤”QV;cƒïø@l³hÁã®›¸:­g½Îğ°v×dF¡ğØOE|ïIâÄ¨%V†¨¶×S)š½U¬PU‹ccŞÈÇVrïa3<§sA»ze”jŠ&›:±±>5è®Öê¡/òªŠÙŞÕÙŒ\À{S>Ï`’óOHÕœÜG,wQÜNàr“íŞÔ¤ëUœßè¤QåVµ"¶é..w!„Ö=]c¤Æ¦•¾*²9eêoAÄÙêJ÷5g!Àı
¼{}êææÆ­ZÌı{mOü#Ós
Úµù{,ÌÄêZ¬§ag:]“'}Fe±š?42Jß&ˆ6?ä)›|ÔG9Í¤Á$Z6K”kúÅ«¤ƒUğºm|x|qy~üâááÑéş«#ÏaB1üËYÎ­M·VÓå/ÉîK;&]¸;#2ÉB•İ—YØÁzØF.daûwÀÖ‰ün-`#2ß®…tS 4	ïAn#Ó·ùÔ\uúLY{ p§‚¬=V07†æx¡¡şB‹°O_bïrù:ÎÆg·96Ü>MäúÎ9‘´É˜æîÍ«¯âS: |^fOÎN¶f>èütaìè<ï“Ò¥ß¢ë1Ô'9¹¼¨°vƒ/¬3?Ö¸àÛ[óğŒ”/xÆæ¿r¨ÚpšKÛT]Xc°ùÜšoÆFìW6„/¡b•¥S}·”ª_N‹C0ÎB™Üš/#€ˆCûíƒJãzr4],şŠY.Ã2‘¹E<Ã^jE44¨ºŠSåŒÅ³y¬§öÛ4ÎuY(ûuùÔõÂ~Sø}óÜ„™ıBÅ‡_²Œ±Š`	Á£Ú›-Û6ŞŠx<hòŸ¦Åî£º@G£AR÷œFe¯täxË#Y¬Ï¬ôo×…D`ÜÙozÏ¥ª¼ÀÑ);şŒŒ¸‘óbˆ5Æ‡UÇ;™‡SÈõ¢ùÕ tûø.ÆŒ°ÌUWğıÑb<Ìï]©İ¥²'<R‡?‹Æ¥Ş^‚^¨W±.bÕ]Fä¨c{2ëOéÜÃ"Û1‡FÀ‹iÿÛo¶`«Ë‘¶é½<Ş?şp~vzytz¸—‚y¤`˜2¤ß.Uˆ„ËÖí›VZÏeÀú3Ñöä	¶ÔV„ÔàÃù5ß{ï^‰õ&óÉ{ÜwŸØ½òé,ƒ’ö›üó§PÄN¬V¼§{œv¶¦_hê AY	¨ÿ©màæ¢1±êæ1õİÍ¦U;}c6¤ÒW“:nzu Nï¸…xGuT]Q~(ª£{ñs›s_ş…|}ÃÊs{iµÁ‡»ÿmïX{Û8ıZşŠÃ…%Ù¤õ0åÄ?%.4A
ùP@ A‰G‹)±¤h9Ô“8ˆíH…d£Š\ÃEŠE#»5à8U\ÿƒG*Ÿú:³ïİÛãQ¶lèü ÷vgwgö1373¤ïjKè°V=J^ïñF&NåA.<..Ê%òf…¾:8×*ÏQ»u4õñ>g&ÇËi—HˆfyCÓåK@ˆ¶è-â“ùàpÏe•ò¤€aSá6/1©©è#I'¬?Ø¤Âõ™[•³ieˆy!(W¼š¤Ë«‹^vm6=Q„¿—ŞšFgPÑæ<åËY(b[†i}4>¤ê†0Cªğ(NEhÏÙ˜åÄÈZZ›=ĞR¦SÆeX¹ö'19{öÃ³§•ş[«Ë4(øsX%'‰nû¬\Ã—\äåğÄùñ7}m\‡aan¾^;J6C\ßêµ’Æğb"Çùüf*{”‹€şK/¨ÒV"FÒkJ›L‘ÆDCÖ×¼åzEº" ÓYM÷í…Z“”,“KG€F Á'Ü3::,œ@[gGzÍ RÁ™¯-«3MòˆëŠæNÈ5ës5u=ˆ—øÁ…!âív*ŸÜëIàÀ:Œîüd":|ÿ_ÁvX™á™%!¨r£C_=›ÅûL®`»GNJ»‰ÈÊtp*¹ª¸tZmŒ’«µ=õæøãz¥XµĞéŸ<•/÷šüM÷É‡qöİ3ïsT¸à‘³– ä7dŞOéÇÏ%4X—@Ø)&H9i5í™dAËk“¥jAmÃ8Å”­4~v¹¹Rdì-­åÅHöíâ¯ĞwW°š°u×†­Ôâ¯‡$Â3Õç¨#XC~‰?—[†…¾Ú9»+ŸHş,äOQÜƒÇh—$‘YX¥˜MkÌú)å²RÂ€p‘±ÀFãÆ0>:qùäQ0–g>}ÅñYß&|PÓ„ÀÄt…	hí&÷—ª¬,|l5ğR#òîÇaG[º‚A*èq‰‘Á”Ëå`yĞtÇÏÃâh'mLWVkS?MÓ6şÚÛs7O—Å[.1³:@EÆBÎ!(ÉuVjõöËcvùÂYcí„±%+Ö¦Ì]ö0Ab¡5Z¸{±›F×ˆo––ªõ2^ú|kÏLÁ«GC³Œ"b´}µº¢ÍÛ„^àæÊÁ	µ;ÕjíBÑ¯ÎG-I*V­rP·ˆÏC+‹³ yØQv}1?––]Å(i…ÚğYX^­tšuf€JÖ&Ñ­PUCˆ1Ê›MO^ÊşŸ)Qr¹òÕrˆ)-‡çüås3} ş™Ìø¨&Ë}©±2g7S³|Í{£gI]Ö\_àAš˜›‚d¸*{Ù\Ö²ærb+i,é2YGh]Éœ;ZõT…-G“]Í™-m:¬qnÙ1Y2®­ÿoêÀ/D“Õö_:rêºë«RXÛ@`%AD’æ9óş™™¡5Oyô‘®ÆŒ·ÒòÂµ\ù$rÓ¼ñSÑsú£%yÅ/7ôÈQ[^¶QÿpF¿1ÔûÄŒMöêéÂ+Ä]sãQœs}­µFOúîŸ•×úÕV™DÒtšÌó»³ÄV.‹˜Câ5HÜ`JÌ«È#^uÄë­Ş4@ğ-”ëÔïem¯Ò!±ô	H!¾âh™z¥ùŸÙ ^Tòg–ÿùT¡—ÿ}jrú¤™ÿ½prÜå~IùŸ;íÉ,‡…™â‰ Sy/¢^›Ã„’)nƒ#‘£>ÜªÍDÎŒ¥	Z-Ï?¸÷Cwÿ¯4ZçàÉúÁİk½¿\Ù†iòt¶ãPİbïKô¸)­|ÜÈ;`˜Ã^ÿØyËuPL‚QAÇ‡pò Òi÷ÑõŞæ½ŞµËıí+ıûıı;ıì‡ş
D[ù~ºşğÏî£ï{ßÿ>÷vş^ŞîîïwouŸìõ6ô%Z:JşUdŠ!oµÙÍ@¼£ñ)&Yš›dè±—ÏSlƒ&™¨œÁ»ài©Ùõ‡f<,Ë\§ÖaäB`Ô—›‹$‡sçæ’=L¦Ğj·æs<©®Ò†¦Ñ²õÊ³P’Q}ß ÙG_E&%5ı‹•ZËË5™Ã›œ$½	«j¹úKÚÒD(Í•‹~Lí<<Ì§GÈpe~›id*™w3dfFåš˜obœJ\wÀbÀ!kÓ†7îxj-Xá·_t÷‡Wï{JØ²QïÁnïÊ×§õ†÷?÷Ä2x{ÿî>ú—§ş(.îwz;_†{?†Ú=ñóÖNøé×áÎnøÙÃpïÓş7{áã­Ş­‡?q=\¿®ß Œı¯`ëÀP 1lÜşİ½ƒ½oaˆO.÷¿Ûï]½IÇÊr©­)†©ç^÷biãK`6ÄÃ¯mX­<ˆ™-/ëâEËCš;1q3í¢Ôdé4$Ï~#¤`™@ópG€¹7WrrkÑ[ }ˆÇçÆ²ºGUÑZ&:ˆ)
ípTXçÙÖêĞM¤‘òŒlıÃÆÆƒºÕ¹šv´j‡F”ö©_88Bù^ñ/²ù¯0]0ÿcbúä´“ÿ^‘üWZ©5ğ´l4‹ìNôµKÑ…:xî•H"¯ UL¯ißI‚IPn* Ş–È/ı`õ;©‘Â6â ¥ÑêN¾ÇÉÿ"Me¸+¦5,,g%?U8†4ı@~ÁG>„¹ŒÔ¼cŞÄ(=‹hFF!J˜sÁïù–ú¬GFôÄîÊ£eÖÉÒŒ:oMM72íLeTf%š]Êz|¸>J«*2šwğõIzTÖyÌ†÷XVñkwæJí^á¼4j(ó¢÷àªa6Túé´Ùop˜nµç)&&?Ãp@q£0ÉYh0ƒAQFGœŒ¼ÊåúUR‹Ÿ<g^Ä7>%EL*)¼÷& ÄxÅRŸz´pÒ'¾rïA`!¨_Ô¼*”&TJ0›p]KT£fµ1¥ËÅ©V!7»GH~EĞ4¢ªò	x‘_1º
dAj²C0o±À¤MÌ¬¡òÒŸ]Âtaj	~~zóªåÏÖ-k¡'?É¦æ—øf±¥…Ùµ:½B>„SÜÚ|ºµ®ü¹m–›ıo¨õ/IMcÊåP#˜6’«˜ãOš°›V¼©Á˜¬Áï˜e²‘„v3ºv6,PÉ3×Ép<¾-Ì_Ëâås"ÿ7nmÇcÛ²š¹üMœT’Ë¢S•ø–ª˜¡–iøb&j«d”(cˆ,4‘KŸÓ7ElÛêgµšø8d™n@•˜!Ú¦g?UöˆŞv…Õ¤ÿÍ£ğ³½­û½ë{½›Pòğ¸'ì‹áıÏ»?m‡;»^zM\—Ú^¸~£÷åww¯B.ĞÛ¤Kœ‰– İÁ|f5ùıöîön=<­÷}Râ×³-Å8D Ê{_Üg ²¨ıêÂê%§ø:pàÀ8pàÀ8pàÀ8pàÀ8pàÀ8ø/T$ä    