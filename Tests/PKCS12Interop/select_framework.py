"""Read the Xcode-resolved binary package's macOS slice; never search other frameworks."""
import json,os,pathlib,platform,plistlib,subprocess,sys
P=pathlib.Path
fw=P(sys.argv[1]).resolve()
assert fw.name=='OpenSSL.xcframework' and (fw/'Info.plist').is_file()
repo=P(__file__).resolve().parents[2];lock=json.loads((repo/'Feather.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved').read_text())
pins=[x for x in lock['pins'] if x['identity']=='openssl' and x['location'].lower().removesuffix('.git')=='https://github.com/krzyzanowskim/openssl']
assert len(pins)==1
checkout=fw.parent.parent;assert fw==checkout/'Frameworks/OpenSSL.xcframework'
assert subprocess.check_output(['git','-C',str(checkout),'rev-parse','HEAD'],text=True).strip()==pins[0]['state']['revision']
assert not subprocess.check_output(['git','-C',str(checkout),'status','--porcelain','--','Frameworks/OpenSSL.xcframework']).strip()
m=plistlib.loads((fw/'Info.plist').read_bytes())
rows=[x for x in m['AvailableLibraries'] if x.get('SupportedPlatform')=='macos' and not x.get('SupportedPlatformVariant') and platform.machine() in x['SupportedArchitectures']]
assert len(rows)==1
row=rows[0];assert row['LibraryPath']=='OpenSSL.framework'
folder=(fw/row['LibraryIdentifier']/row['LibraryPath']).resolve()
assert folder.is_relative_to(fw) and (folder/'OpenSSL').is_file() and (folder/'Headers'/'evp.h').is_file()
binary=(folder/'OpenSSL').resolve()
assert binary.is_relative_to(folder)
subprocess.run(['xcrun','lipo',str(binary),'-verify_arch',platform.machine()],check=True,stdout=subprocess.DEVNULL)
print(folder)
