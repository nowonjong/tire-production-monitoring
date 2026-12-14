# 타이어 생산관리 및 비전 불량 검사

카메라 검사와 컨베이어 제어를 작업자·관리자 화면에 연결한 팀 프로젝트입니다. YOLO·OpenCV 검사, C# 중앙 서버, WinForms, MFC, Raspberry Pi, Arduino를 사용했습니다.

## 담당 역할

WinForms TCP/IP 실시간 채팅, MFC 인수인계, LED·부저 경고, 실행 앱과 소스 분리 및 배포 자동화.

## 구성 및 실행

Windows Visual Studio에서 [솔루션](TireProductionBase.sln)을 엽니다. .NET 및 C++ MFC 작업 부하가 필요합니다. [검사 및 라인 제어](RaspberryPi), [컨베이어 펌웨어](Arduino). 실장비 주소·영상 스트림과 검사 모델은 환경에 맞게 준비하세요.
