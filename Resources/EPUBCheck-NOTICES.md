# Bundled native validator / Встроенный нативный валидатор

Folio's own code remains MIT. EPUBCheck is compiled ahead of time from its
unmodified official upstream distribution; the application contains the generated
executable and required native helper libraries, not a Java launcher or JRE.

- [EPUBCheck 5.4.0](https://github.com/w3c/epubcheck/releases/tag/v5.4.0),
  maintained by DAISY for W3C, BSD-3-Clause (see original LICENSE.txt). Exact
  corresponding source: https://github.com/w3c/epubcheck/tree/a51f751b986ac424488586aae75c43d047bbdc53 .
- [GraalVM Community 25.6.5.1](https://github.com/graalvm/graalvm-ce-builds/releases/tag/graal-25.6.5.1),
  Native Image including GPLv2 with Classpath Exception runtime components;
  vendor licenses and module/component notices in `licenses/GraalVM`.
  Exact source archives: https://github.com/oracle/graal/tree/db58d6521e3030e12eb3a26bfb1a92f0123c6de9
  and https://github.com/graalvm/labs-openjdk/tree/216bad020e32650a21eca0965cd2625608d124bb .
  The exact toolchain's JDK and SubstrateVM source ZIPs, original release metadata,
  and the actual Native Image reachability configuration are also provided in
  `ThirdPartySources` alongside Folio.app. Any generated JNI compatibility
  shims (e.g. libjvm/libjava) are native helper libraries, not a full JVM.
- Saxon-HE 11.4 (MPL 2.0), part of EPUBCheck. Corresponding source JAR:
  https://repo.maven.apache.org/maven2/net/sf/saxon/Saxon-HE/11.4/Saxon-HE-11.4-sources.jar .
- All original EPUBCheck third-party notices and embedded component licenses
  recovered from the pinned upstream JARs are in `licenses/EPUBCheck`.

The build script, pinned toolchain and validator hashes, source archives and
Native Image metadata are distributed with the release. Keep all component
licenses and third-party sources together when redistributing. Folio is not a
W3C-certified product. The standard validator is launched only on explicit
request; the quick built-in structural check remains available.

В приложении нет отдельной установки Java, системной JVM или JRE. Валидатор
скомпилирован в нативный бинарник, использует необходимые нативные библиотеки
и запускается только по запросу пользователя. Исходники и лицензии сторонних
компонентов включены в архив выпуска.
