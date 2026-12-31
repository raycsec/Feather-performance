"""Verify an exact non-skipped XCTest and its bounded anonymous, read-only storage facts."""
import json, pathlib, re, subprocess, sys

METHODS = {'synthetic':'testRealLibraryDocumentExportAndHistory','frozen':'testFrozenDevicePackageInChinese'}

def check(summary,tree,method):
    if summary.get('passedTests')!=1 or summary.get('failedTests')!=0 or summary.get('skippedTests')!=0:
        raise ValueError('incorrect XCTest counts')
    def cases(nodes):
        for node in nodes:
            if node.get('nodeType')=='Test Case':
                yield (node.get('nodeIdentifier') or node.get('name',''),node.get('result','').lower())
            else:
                yield from cases(node.get('children',[]))
    actual=list(cases(tree['testNodes']))
    if len(actual)!=1 or actual[0][1]!='passed' or not re.fullmatch(r'(?:FeatherSmoke[ ./])*'+method+r'(?:\(\))?',actual[0][0]):
        raise ValueError('incorrect XCTest method')

def main():
    case,bundle=sys.argv[1:];method=METHODS[case]
    def read(part):
        return json.loads(subprocess.check_output(['xcrun','xcresulttool','get','test-results',part,'--path',bundle],timeout=60))
    check(read('summary'),read('tests'),method)

if __name__=='__main__':main()
