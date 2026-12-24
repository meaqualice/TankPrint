from zipfile import ZipFile
from pathlib import Path
from uuid import uuid4
folder=Path("build/word-test")
folder.mkdir(parents=True,exist_ok=True)
# Fresh, visible, role-specific cohort identifiers make an older, visually similar PDF
# unusable as evidence for this run. Keep both markers on existing text lines.
cohort=uuid4().hex[:16].upper()
settings_type='<Override PartName="/word/settings.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml"/>'
settings_relation='<Relationship Id="rSettings" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings" Target="settings.xml"/>'
settings_xml='<w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:compat><w:compatSetting w:name="compatibilityMode" w:uri="http://schemas.microsoft.com/office/word" w:val="15"/></w:compat></w:settings>'
with ZipFile(folder/'中文排版.docx','w') as z:
    z.writestr('[Content_Types].xml',f'''<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>{settings_type}</Types>''')
    z.writestr('word/settings.xml',settings_xml)
    z.writestr('word/_rels/document.xml.rels',f'<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">{settings_relation}</Relationships>')
    z.writestr('_rels/.rels','''<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>''')
    z.writestr('word/document.xml','''<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"><w:body><w:p><w:r><w:t>TankPrint 01 中文排版验证</w:t></w:r></w:p><w:tbl><w:tblGrid><w:gridCol w:w="3000"/><w:gridCol w:w="3000"/></w:tblGrid><w:tr><w:tc><w:p><w:r><w:t>表格</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Table 42</w:t></w:r></w:p></w:tc></w:tr></w:tbl><w:p><w:r><w:br w:type="page"/><w:t>TankPrint 02 公式</w:t></w:r></w:p><w:p><m:oMath><m:f><m:num><m:r><m:t>1</m:t></m:r></m:num><m:den><m:r><m:t>2</m:t></m:r></m:den></m:f></m:oMath></w:p><w:sectPr><w:pgSz w:w="11906" w:h="16838"/></w:sectPr></w:body></w:document>''')

# An absent typeface, a real table, a tracked replacement, a comment and a
# forced page break. Keep each probe identifiable in extracted PDF text.
with ZipFile(folder/'中文排版.docx') as base, ZipFile(folder/'review.docx','w') as out:
    out.writestr('_rels/.rels',base.read('_rels/.rels'))
    out.writestr('[Content_Types].xml',base.read('[Content_Types].xml').decode().replace('</Types>',
        '<Override PartName="/word/comments.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.comments+xml"/></Types>'))
    out.writestr('word/settings.xml',base.read('word/settings.xml'))
    out.writestr('word/_rels/document.xml.rels',f'''<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      {settings_relation}<Relationship Id="rComment" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments" Target="comments.xml"/>
    </Relationships>''')
    out.writestr('word/comments.xml','''<w:comments xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
      <w:comment w:id="0" w:author="Reviewer" w:date="2025-01-01T00:00:00Z"><w:p><w:r><w:t>NOTE77</w:t></w:r></w:p></w:comment>
    </w:comments>''')
    out.writestr('word/document.xml',f'''<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
      <w:p><w:r><w:rPr><w:rFonts w:ascii="TankPrintMissingFont987" w:hAnsi="TankPrintMissingFont987" w:eastAsia="TankPrintMissingFont987"/></w:rPr><w:t>FONT42 中文字体替换</w:t></w:r></w:p>
      <w:tbl><w:tblPr><w:tblW w:w="6000" w:type="dxa"/></w:tblPr><w:tblGrid><w:gridCol w:w="3000"/><w:gridCol w:w="3000"/></w:tblGrid>
      <w:tr><w:tc><w:p><w:r><w:t>LEFT11</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>RIGHT22</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
      <w:p><w:del w:id="1" w:author="Editor" w:date="2025-01-01T00:00:00Z"><w:r><w:delText>OLD33</w:delText></w:r></w:del>
      <w:ins w:id="2" w:author="Editor" w:date="2025-01-01T00:00:00Z"><w:r><w:t>NEW44</w:t></w:r></w:ins></w:p>
      <w:p><w:commentRangeStart w:id="0"/><w:r><w:t>ANCHOR55</w:t></w:r><w:commentRangeEnd w:id="0"/><w:r><w:commentReference w:id="0"/></w:r></w:p>
      <w:p><w:r><w:br w:type="page"/><w:t>PAGE66 REV{cohort}</w:t></w:r></w:p>
      <w:sectPr><w:pgSz w:w="11906" w:h="16838"/></w:sectPr></w:body></w:document>''')

# An automatic (not page-break-separated) multipage table. The labels bracket a
# typeset OMML fraction so the PDF regression can measure its *ink*, not just text.
def run(text, font=None):
    fonts = ('<w:rFonts w:ascii="{0}" w:hAnsi="{0}" w:eastAsia="{0}"/>'.format(font)
             if font else '')
    return f'<w:r><w:rPr>{fonts}<w:sz w:val="22"/></w:rPr><w:t xml:space="preserve">{text}</w:t></w:r>'
def cell(text):
    return '<w:tc><w:tcPr><w:tcW w:w="3200" w:type="dxa"/></w:tcPr><w:p>'+run(text)+'</w:p></w:tc>'
rows = ''.join(
    '<w:tr><w:trPr><w:cantSplit/><w:trHeight w:val="540" w:hRule="atLeast"/></w:trPr>'
    + cell(f'LROW{i:02}') + cell(f'RROW{i:02}') + '</w:tr>' for i in range(1, 37))
body = ('<w:p>'+run('KNOWNFONT41','Georgia')+run(' LAY'+cohort)+'</w:p><w:p>'
        +run('MISSINGFONT42','TankPrintMissingFont987')+'</w:p>'
        +'<w:p>'+run('MATHLEFT17 ')+'<m:oMath><m:f><m:num><m:r><m:t>8</m:t></m:r></m:num>'
        +'<m:den><m:r><m:t>3</m:t></m:r></m:den></m:f></m:oMath>'+run(' MATHRIGHT19')+'</w:p>'
        +'<w:tbl><w:tblPr><w:tblW w:w="6400" w:type="dxa"/><w:tblLayout w:type="fixed"/></w:tblPr>'
        +'<w:tblGrid><w:gridCol w:w="3200"/><w:gridCol w:w="3200"/></w:tblGrid>'+rows+'</w:tbl>'
        +'<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1134" w:left="1134" w:right="1134" w:bottom="1134"/></w:sectPr>')
with ZipFile(folder/'中文排版.docx') as base, ZipFile(folder/'layout.docx','w') as out:
    for name in ('_rels/.rels','word/_rels/document.xml.rels','word/settings.xml'):
        out.writestr(name,base.read(name))
    out.writestr('[Content_Types].xml', base.read('[Content_Types].xml'))
    out.writestr('word/document.xml', '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
                 'xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"><w:body>'
                 + body + '</w:body></w:document>')

# Independent modern, single-paragraph control with no table, comments, formula or missing fonts.
with ZipFile(folder/'中文排版.docx') as base, ZipFile(folder/'modern-plain.docx','w') as out:
    for name in ('_rels/.rels','word/_rels/document.xml.rels','word/settings.xml','[Content_Types].xml'):
        out.writestr(name,base.read(name))
    out.writestr('word/document.xml', f'<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>TankPrint modern control PLAIN{cohort}</w:t></w:r></w:p><w:sectPr><w:pgSz w:w="12240" w:h="15840"/></w:sectPr></w:body></w:document>')

# Check actual OPC relationships and content types, not merely a loose settings.xml.
from xml.etree import ElementTree as ET
W='{http://schemas.openxmlformats.org/wordprocessingml/2006/main}'
for stem in ('中文排版','review','layout','modern-plain'):
    with ZipFile(folder/(stem+'.docx')) as z:
        for name in z.namelist():
            ET.fromstring(z.read(name))
        rels=ET.fromstring(z.read('word/_rels/document.xml.rels'))
        assert any(r.get('Type','').endswith('/settings') and r.get('Target')=='settings.xml' for r in rels)
        assert any(t.get('PartName')=='/word/settings.xml' and t.get('ContentType','').endswith('wordprocessingml.settings+xml') for t in ET.fromstring(z.read('[Content_Types].xml')))
        modes=[e.get(W+'val') for e in ET.fromstring(z.read('word/settings.xml')).iter(W+'compatSetting')
               if e.get(W+'name')=='compatibilityMode' and e.get(W+'uri')=='http://schemas.microsoft.com/office/word']
        assert modes==['15']

(folder/'fixture-id.txt').write_text(cohort+'\n',encoding='ascii')
