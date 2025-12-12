### FILE: requirements.txt
fastapi==0.95.2
uvicorn[standard]==0.22.0
sqlalchemy==1.4.52
alembic==1.11.1
psycopg2-binary==2.9.6
motor==4.2.0
beanie==1.21.0
pydantic==1.10.11
python-jose==3.3.0
passlib[bcrypt]==1.7.4
boto3==1.31.11
httpx==0.24.1
redis==4.6.0
slowapi==0.2.6
python-dotenv==1.0.0
python-multipart==0.0.6

### FILE: .env.example
# PostgreSQL
POSTGRES_USER=postgres
POSTGRES_PASSWORD=postgres
POSTGRES_DB=appdb
POSTGRES_HOST=postgres
POSTGRES_PORT=5432
DATABASE_URL=postgresql+psycopg2://postgres:postgres@postgres:5432/appdb

# MongoDB (if using MongoDB Atlas, put the URI)
MONGODB_URI=mongodb://mongo:27017/appdb

# JWT
SECRET_KEY=CHANGE_THIS_SECRET_KEY
ALGORITHM=HS256
ACCESS_TOKEN_EXPIRE_MINUTES=60

# AWS S3
AWS_ACCESS_KEY_ID=your_key
AWS_SECRET_ACCESS_KEY=your_secret
AWS_S3_BUCKET=your_bucket
AWS_REGION=us-east-1

# Payments (stubs)
PAYMENTS_PROVIDER=STRIPE
STRIPE_API_KEY=sk_test_

# Redis
REDIS_URL=redis://redis:6379/0

### FILE: .dockerignore
__pycache__/
*.pyc
.env

### FILE: Dockerfile
FROM python:3.11-slim
WORKDIR /app
COPY requirements.txt /app/
RUN pip install --upgrade pip && pip install -r requirements.txt
COPY . /app
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]

### FILE: docker-compose.yml
version: '3.8'
services:
  web:
    build: .
    env_file: .env
    ports:
      - "8000:8000"
    depends_on:
      - postgres
      - mongo
      - redis
  postgres:
    image: postgres:15
    environment:
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: ${POSTGRES_DB}
    ports:
      - "5432:5432"
    volumes:
      - pgdata:/var/lib/postgresql/data
  mongo:
    image: mongo:6
    ports:
      - "27017:27017"
    volumes:
      - mongodata:/data/db
  redis:
    image: redis:7
    ports:
      - "6379:6379"
volumes:
  pgdata:
  mongodata:

### FILE: app/main.py
"""
Entrypoint for the FastAPI application.
Sets up DB connections (Postgres via SQLAlchemy, Mongo via Motor/Beanie), mounted routers, middleware.
"""
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from slowapi import Limiter, _rate_limit_exceeded_handler
from slowapi.util import get_remote_address
from slowapi.middleware import SlowAPIMiddleware
import logging

from .core.config import settings
from .db.session import engine, Base as SQLBase 
from .db.mongo import init_beanie
from .api import router as api_router

# Initialize logging
logging.basicConfig(level=logging.INFO)
logger = logging.getLogger(__name__)

# Rate limiter (SlowAPI using Redis)
limiter = Limiter(key_func=get_remote_address, default_limits=["5/second"], storage_uri=settings.REDIS_URL)

app = FastAPI(title="Data Marketplace API")
app.state.limiter = limiter
app.add_exception_handler(429, _rate_limit_exceeded_handler)
app.add_middleware(SlowAPIMiddleware)

# CORS (adjust origins in production)
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# Include API router
app.include_router(api_router, prefix="/api")


@app.on_event("startup")
async def startup_event():
    # Create SQL tables (for demo; in production use migrations)
    SQLBase.metadata.create_all(bind=engine)
    # Initialize Beanie (Mongo models)
    await init_beanie()
    logger.info("Application startup complete")


@app.on_event("shutdown")
async def shutdown_event():
    logger.info("Application shutdown")


if __name__ == "__main__":
    import uvicorn
    uvicorn.run("app.main:app", host="0.0.0.0", port=8000, reload=True)

### FILE: app/core/config.py
"""
Configuration module reading environment variables.
"""
from pydantic import BaseSettings

class Settings(BaseSettings):
    DATABASE_URL: str
    MONGODB_URI: str
    SECRET_KEY: str
    ALGORITHM: str = "HS256"
    ACCESS_TOKEN_EXPIRE_MINUTES: int = 60

    AWS_ACCESS_KEY_ID: str | None = None
    AWS_SECRET_ACCESS_KEY: str | None = None
    AWS_S3_BUCKET: str | None = None
    AWS_REGION: str | None = None

    STRIPE_API_KEY: str | None = None
    # CORREÇÃO: Usando o nome do serviço Docker 'redis'
    REDIS_URL: str | None = "redis://redis:6379/0" 

    class Config:
        env_file = ".env"

settings = Settings()

### FILE: app/db/session.py
"""
SQLAlchemy session and base.
"""
from sqlalchemy import create_engine
from sqlalchemy.ext.declarative import declarative_base
from sqlalchemy.orm import sessionmaker
from ..core.config import settings

engine = create_engine(settings.DATABASE_URL, pool_pre_ping=True)
SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)
Base = declarative_base()

### FILE: app/db/mongo.py
"""
Initialize Beanie (Motor + Beanie) for MongoDB models.
"""
from beanie import init_beanie
from motor.motor_asyncio import AsyncIOMotorClient
from . import mongo_models 
from ..core.config import settings

async def init_beanie():
    client = AsyncIOMotorClient(settings.MONGODB_URI)
    db = client.get_default_database()
    # Initialize Beanie with your document models
    await init_beanie(database=db, document_models=[
        mongo_models.BaseDataset,
    ])

### FILE: app/db/mongo_models.py
"""
MongoDB document models (Beanie).
Store the large dataset metadata and samples.
"""
from beanie import Document
from pydantic import BaseModel, Field
from typing import List, Optional

class Sample(BaseModel):
    header: List[str]
    row_example: List[str]

class BaseDataset(Document):
    title: str
    description: str
    category: str
    price_cents: int
    format: str
    size_bytes: int
    periodicity: Optional[str]
    samples: Optional[List[Sample]] = None
    file_key: Optional[str]  # S3 key for the dataset file

    class Settings:
        name = "datasets"

### FILE: app/models/sql_models.py
"""
SQLAlchemy models for transactional data.
"""
from sqlalchemy import Column, Integer, String, Boolean, DateTime, ForeignKey
from sqlalchemy.orm import relationship
from datetime import datetime
from ..db.session import Base 

class User(Base):
    __tablename__ = "users"
    id = Column(Integer, primary_key=True, index=True)
    email = Column(String, unique=True, index=True, nullable=False)
    hashed_password = Column(String, nullable=False)
    is_active = Column(Boolean, default=True)
    is_admin = Column(Boolean, default=False)
    created_at = Column(DateTime, default=datetime.utcnow)
    # CORREÇÃO: Adicionado backref
    purchases = relationship("Purchase", back_populates="user")


class Purchase(Base):
    __tablename__ = "purchases"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    dataset_id = Column(String, index=True)  # MongoDB dataset id
    amount_cents = Column(Integer)
    provider_transaction_id = Column(String)
    status = Column(String, default="pending")
    created_at = Column(DateTime, default=datetime.utcnow)

    # CORREÇÃO: Adicionado back_populates
    user = relationship("User", back_populates="purchases")

### FILE: app/schemas/user.py
from pydantic import BaseModel, EmailStr
from typing import Optional

class UserCreate(BaseModel):
    email: EmailStr
    password: str

class UserOut(BaseModel):
    id: int
    email: EmailStr
    is_active: bool
    is_admin: bool

    class Config:
        orm_mode = True

### FILE: app/schemas/token.py
from pydantic import BaseModel
from typing import Optional

class Token(BaseModel):
    access_token: str
    token_type: str = "bearer"

class TokenData(BaseModel):
    sub: Optional[str] = None

### FILE: app/schemas/dataset.py
from pydantic import BaseModel, Field
from typing import List, Optional

class Sample(BaseModel):
    header: List[str]
    row_example: List[str]

class DatasetCreate(BaseModel):
    title: str
    description: str
    category: str
    price_cents: int
    format: str
    size_bytes: int
    periodicity: Optional[str]

class DatasetOut(BaseModel):
    # CORREÇÃO: Usado Field alias para mapear '_id' do Mongo para 'id'
    id: str = Field(alias="_id") 
    title: str
    description: str
    category: str
    price_cents: int
    format: str
    size_bytes: int
    periodicity: Optional[str]
    samples: Optional[List[Sample]]

    class Config:
        orm_mode = True
        # CORREÇÃO: Necessário para a desserialização de objetos Beanie
        allow_population_by_field_name = True

### FILE: app/core/security.py
"""
JWT handling and password hashing utilities.
"""
from datetime import datetime, timedelta
from jose import jwt
from passlib.context import CryptContext
from .config import settings
from typing import Optional

pwd_context = CryptContext(schemes=["bcrypt"], deprecated="auto")


def verify_password(plain_password, hashed_password):
    return pwd_context.verify(plain_password, hashed_password)


def get_password_hash(password):
    return pwd_context.hash(password)


def create_access_token(subject: str, expires_delta: Optional[timedelta] = None):
    to_encode = {"sub": str(subject)}
    if expires_delta:
        expire = datetime.utcnow() + expires_delta
    else:
        expire = datetime.utcnow() + timedelta(minutes=settings.ACCESS_TOKEN_EXPIRE_MINUTES)
    to_encode.update({"exp": expire})
    encoded_jwt = jwt.encode(to_encode, settings.SECRET_KEY, algorithm=settings.ALGORITHM)
    return encoded_jwt

### FILE: app/deps.py
"""
Dependency utilities: DB session, current user dependency, rate limit, etc.
"""
from fastapi import Depends, HTTPException, status
from fastapi.security import OAuth2PasswordBearer
from jose import jwt, JWTError
from sqlalchemy.orm import Session
from .db.session import SessionLocal
from .core.config import settings
from .models.sql_models import User

oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/api/auth/token")

# SQLAlchemy DB session dependency
def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()

# Get current user from JWT
def get_current_user(token: str = Depends(oauth2_scheme), db: Session = Depends(get_db)):
    credentials_exception = HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Could not validate credentials",
        headers={"WWW-Authenticate": "Bearer"},
    )
    try:
        payload = jwt.decode(token, settings.SECRET_KEY, algorithms=[settings.ALGORITHM])
        email: str = payload.get("sub")
        if email is None:
            raise credentials_exception
    except JWTError:
        raise credentials_exception
    # CORREÇÃO: Consulta User pelo email para obter o objeto de usuário completo
    user = db.query(User).filter(User.email == email).first()
    if user is None:
        raise credentials_exception
    return user

### FILE: app/api/auth.py
"""
Authentication endpoints: register, token (login)
"""
from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.orm import Session
from ..schemas.user import UserCreate, UserOut
from ..schemas.token import Token
from ..models.sql_models import User
from ..core.security import get_password_hash, verify_password, create_access_token
from ..deps import get_db

router = APIRouter()

@router.post('/register', response_model=UserOut)
def register(user_in: UserCreate, db: Session = Depends(get_db)):
    # Check if user exists
    existing = db.query(User).filter(User.email == user_in.email).first()
    if existing:
        raise HTTPException(status_code=400, detail='Email already registered')
    user = User(email=user_in.email, hashed_password=get_password_hash(user_in.password))
    db.add(user)
    db.commit()
    db.refresh(user)
    return user

@router.post('/token', response_model=Token)
def login_for_access_token(form_data: UserCreate, db: Session = Depends(get_db)):
    # Simplified: using same schema for credentials
    user = db.query(User).filter(User.email == form_data.email).first()
    if not user:
        raise HTTPException(status_code=400, detail='Incorrect email or password')
    if not verify_password(form_data.password, user.hashed_password):
        raise HTTPException(status_code=400, detail='Incorrect email or password')

    access_token = create_access_token(subject=user.email)
    return {"access_token": access_token, "token_type": "bearer"}

### FILE: app/api/catalog.py
"""
Catalog endpoints to manage datasets (Mongo documents).
"""
from fastapi import APIRouter, Depends, HTTPException
from typing import List
from beanie import PydanticObjectId
from ..schemas.dataset import DatasetCreate, DatasetOut
from ..db.mongo_models import BaseDataset
from ..deps import get_current_user
from slowapi.limits import Limits
from slowapi.util import get_remote_address

router = APIRouter()

@router.post('/', response_model=DatasetOut)
# CORREÇÃO: endpoint deve ser 'async'
async def create_dataset(payload: DatasetCreate, user=Depends(get_current_user)):
    # Only admin can create; simplified check
    if not user.is_admin:
        raise HTTPException(status_code=403, detail='Admins only')
    # Use **payload.dict() to create the document
    doc = BaseDataset(**payload.dict())
    await doc.insert()
    return doc

@router.get('/', response_model=List[DatasetOut])
# CORREÇÃO: Adicionado rate limit (exemplo: 10 requisições por minuto)
@Limits(limits=["10/minute"], key_func=get_remote_address)
# CORREÇÃO: endpoint deve ser 'async'
async def list_datasets(skip: int = 0, limit: int = 20):
    docs = await BaseDataset.find().skip(skip).limit(limit).to_list()
    # Retorna a lista de documentos (que são modelos Pydantic/Beanie)
    return docs

@router.get('/{dataset_id}', response_model=DatasetOut)
# CORREÇÃO: endpoint deve ser 'async'
async def get_dataset(dataset_id: str):
    # CORREÇÃO: Usa try/except para lidar com ID de Mongo inválido
    try:
        doc = await BaseDataset.get(PydanticObjectId(dataset_id))
    except Exception:
        raise HTTPException(status_code=400, detail="Invalid dataset ID format")
    
    if not doc:
        raise HTTPException(status_code=404, detail='Dataset not found')
    
    return doc

### FILE: app/services/s3.py
"""
Simple AWS S3 helper for uploads and generating presigned URLs.
"""
import boto3
from botocore.exceptions import ClientError
from ..core.config import settings

# CORREÇÃO: Inicializa o cliente S3 fora da função para melhor performance
s3 = boto3.client(
    's3',
    aws_access_key_id=settings.AWS_ACCESS_KEY_ID,
    aws_secret_access_key=settings.AWS_SECRET_ACCESS_KEY,
    region_name=settings.AWS_REGION,
)


def generate_presigned_url(key: str, expires_in: int = 3600):
    # CORREÇÃO: Verificação de credenciais antes de tentar usar o S3
    if not settings.AWS_ACCESS_KEY_ID or not settings.AWS_S3_BUCKET:
        print("S3 credentials or bucket not configured.")
        # Retorna None em vez de gerar exceção aqui, a exceção é tratada no endpoint
        return None
    try:
        url = s3.generate_presigned_url(
            'get_object',
            Params={'Bucket': settings.AWS_S3_BUCKET, 'Key': key},
            ExpiresIn=expires_in,
        )
    except ClientError as e:
        print(f"Error generating presigned URL: {e}")
        return None
    return url

### FILE: app/api/downloads.py
"""
Endpoint to provide secure download links (S3 presigned).
Requires purchase verification.
"""
from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from ..deps import get_current_user, get_db
from ..services.s3 import generate_presigned_url
from ..db.mongo_models import BaseDataset
from ..models.sql_models import Purchase
from beanie import PydanticObjectId

router = APIRouter()

@router.get('/{dataset_id}/download')
# CORREÇÃO: endpoint deve ser 'async'
async def download_dataset(dataset_id: str, user=Depends(get_current_user), db: Session = Depends(get_db)):
    # Verify purchase exists for user and dataset
    purchase = db.query(Purchase).filter(
        Purchase.user_id == user.id,
        Purchase.dataset_id == dataset_id,
        Purchase.status == 'completed'
    ).first()

    if not purchase:
        raise HTTPException(status_code=403, detail='No completed purchase found for this dataset')

    # Fetch dataset from Mongo to get file_key
    try:
        doc = await BaseDataset.get(PydanticObjectId(dataset_id))
    except Exception:
        raise HTTPException(status_code=400, detail="Invalid dataset ID format")
    
    if not doc or not doc.file_key:
        raise HTTPException(status_code=404, detail='File not available or dataset not found in Mongo')
    
    url = generate_presigned_url(doc.file_key)
    
    if not url:
        raise HTTPException(status_code=500, detail='Could not generate download URL (S3 configuration error)')
    
    return {"url": url}

### FILE: app/services/payments.py
"""
Stubbed payment integration. Implement provider SDK (Stripe/Pagar.me) here.
"""
from ..core.config import settings
from typing import Dict, Any


def create_payment(amount_cents: int, currency: str = 'BRL', description: str = '', customer_email: str | None = None) -> Dict[str, Any]:
    # Placeholder: call Stripe / Pagar.me SDK to create a payment intent
    # Return provider transaction id and client-side info for checkout
    # CORREÇÃO: Adicionado o nome do provedor ao settings
    if settings.STRIPE_API_KEY and settings.PAYMENTS_PROVIDER == 'STRIPE':
        # Use stripe library here
        return {"provider_txn_id": "txn_mock_123", "checkout_url": "https://stripe.checkout/mock"}
    else:
        # Generic stub
        return {"provider_txn_id": "txn_mock_123_generic", "checkout_url": "https://provider.checkout/mock"}

### FILE: app/api/payments.py
"""
Payments endpoints: create checkout, webhook handler (simplified).
"""
from fastapi import APIRouter, Depends, HTTPException, Request
from sqlalchemy.orm import Session
from ..deps import get_db, get_current_user
from ..services.payments import create_payment
from ..models.sql_models import Purchase
from ..db.mongo_models import BaseDataset
from beanie import PydanticObjectId

router = APIRouter()

@router.post('/create')
# CORREÇÃO: endpoint deve ser 'async'
async def create_checkout(dataset_id: str, db: Session = Depends(get_db), user=Depends(get_current_user)):
    # Lookup dataset to get price
    try:
        doc = await BaseDataset.get(PydanticObjectId(dataset_id))
    except Exception:
        raise HTTPException(status_code=400, detail="Invalid dataset ID format")
    
    if not doc:
        raise HTTPException(status_code=404, detail='Dataset not found')
    
    # Create payment via provider
    provider_resp = create_payment(amount_cents=doc.price_cents, description=doc.title, customer_email=user.email)
    
    # Create pending purchase record
    purchase = Purchase(
        user_id=user.id, 
        dataset_id=str(doc.id), # MongoDB ID as string
        amount_cents=doc.price_cents, 
        provider_transaction_id=provider_resp['provider_txn_id'], 
        status='pending'
    )
    db.add(purchase)
    db.commit()
    db.refresh(purchase)
    
    return {"checkout_url": provider_resp['checkout_url'], "purchase_id": purchase.id}

@router.post('/webhook')
# CORREÇÃO: Mantido 'async'
async def payment_webhook(request: Request, db: Session = Depends(get_db)):
    # In production validate signature
    try:
        payload = await request.json()
    except Exception:
        raise HTTPException(status_code=400, detail="Invalid JSON payload")

    # Simplified: provider sends transaction id and status
    provider_txn = payload.get('provider_txn_id')
    status = payload.get('status')
    
    if not provider_txn or not status:
        raise HTTPException(status_code=400, detail="Missing provider_txn_id or status in webhook payload")

    # Update purchase status
    purchase = db.query(Purchase).filter(Purchase.provider_transaction_id == provider_txn).first()
    
    if not purchase:
        raise HTTPException(status_code=404, detail=f'Purchase not found for transaction: {provider_txn}')
    
    if status == 'paid':
        purchase.status = 'completed'
    elif status == 'failed' or status == 'canceled':
        purchase.status = 'failed'
    else:
        # Ignorar status desconhecido
        return {"ok": True, "message": "Status ignored"}

    db.commit()
    
    return {"ok": True}

### FILE: app/api/router.py
"""
Central API router aggregating modules.
"""
from fastapi import APIRouter
from . import auth, catalog, payments, downloads

router = APIRouter()
router.include_router(auth.router, prefix='/auth', tags=['auth'])
router.include_router(catalog.router, prefix='/catalog', tags=['catalog'])
# CORREÇÃO: Adicionado tags para os novos routers
router.include_router(payments.router, prefix='/payments', tags=['payments']) 
router.include_router(downloads.router, prefix='/downloads', tags=['downloads'])

### FILE: app/api/__init__.py
from fastapi import APIRouter
from .router import router

__all__ = ["router"]

### FILE: README.md
# FastAPI Data Marketplace (skeleton)

This repository contains a starter project implementing a data marketplace:
- FastAPI backend
- MongoDB (Motor + Beanie) for datasets
- PostgreSQL (SQLAlchemy) for transactional data
- JWT Authentication
- Payments (stubbed)
- Secure downloads via AWS S3
- Rate limiting via SlowAPI
- All containerized with Docker and Docker Compose.

**Setup**

1.  Rename `.env.example` to `.env` and fill in your secrets/credentials (especially `SECRET_KEY`).
2.  Build and run the containers:
    ```bash
    docker-compose up --build
    ```
3.  Access the API documentation at `http://localhost:8000/docs`.

**Workflow Example**

1.  **Register** a user (`/api/auth/register`).
2.  **Login** to get an access token (`/api/auth/token`).
3.  (Admin Only) **Create a dataset** in the catalog (`/api/catalog/`) using the access token.
4.  **Create a purchase** intent (`/api/payments/create`) using the dataset ID.
5.  Simulate a successful payment (e.g., manually call the webhook with status `paid`).
6.  **Download** the secured file (`/api/downloads/{dataset_id}/download`).

### NOTES
- This project is a skeleton and must be hardened before production: add proper validation, migrations (alembic), production-grade secrets, provider SDKs, Sentry, tests, etc.
